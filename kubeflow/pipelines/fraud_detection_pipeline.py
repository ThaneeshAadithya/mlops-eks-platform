# ─────────────────────────────────────────────────────────────
# Kubeflow Pipeline — Train → Evaluate → Register → Deploy
# Full MLOps lifecycle as code
#
# Usage:
#   pip install kfp mlflow xgboost scikit-learn
#   python pipeline.py
#   # Upload fraud_detection_pipeline.yaml to Kubeflow UI
# ─────────────────────────────────────────────────────────────

import kfp
from kfp import dsl
from kfp.components import create_component_from_func
from typing import NamedTuple
import os

MLFLOW_URI       = os.getenv("MLFLOW_TRACKING_URI", "http://mlflow.mlflow.svc:5000")
S3_BUCKET        = os.getenv("S3_BUCKET", "ml-models-prod")
KSERVE_NAMESPACE = "model-serving"


def validate_data(
    data_path: str,
    min_rows: int = 10000,
) -> NamedTuple("Output", [("validated_path", str), ("num_rows", int)]):
    """Validate dataset before training — fail fast on bad data."""
    import pandas as pd
    from collections import namedtuple

    df = pd.read_parquet(data_path)
    num_rows = len(df)

    if num_rows < min_rows:
        raise ValueError(f"Dataset too small: {num_rows} rows (min {min_rows})")

    required_cols = ["amount", "merchant_id", "user_id", "is_fraud"]
    missing = [c for c in required_cols if c not in df.columns]
    if missing:
        raise ValueError(f"Missing columns: {missing}")

    return namedtuple("Output", ["validated_path", "num_rows"])(data_path, num_rows)


def train_model(
    data_path: str,
    experiment_name: str,
    mlflow_uri: str,
    n_estimators: int = 200,
    max_depth: int = 8,
) -> NamedTuple("Output", [("model_uri", str), ("run_id", str), ("auc_roc", float)]):
    """Train XGBoost fraud detection model, log everything to MLflow."""
    import mlflow
    import mlflow.xgboost
    import pandas as pd
    import xgboost as xgb
    from sklearn.model_selection import train_test_split
    from sklearn.metrics import roc_auc_score
    from collections import namedtuple

    mlflow.set_tracking_uri(mlflow_uri)
    mlflow.set_experiment(experiment_name)

    df = pd.read_parquet(data_path)
    X = df.drop("is_fraud", axis=1)
    y = df["is_fraud"]
    X_train, X_val, y_train, y_val = train_test_split(X, y, test_size=0.2, random_state=42)

    with mlflow.start_run() as run:
        model = xgb.XGBClassifier(
            n_estimators=n_estimators,
            max_depth=max_depth,
            use_label_encoder=False,
            eval_metric="auc",
        )
        model.fit(X_train, y_train, eval_set=[(X_val, y_val)], verbose=False)

        y_pred = model.predict_proba(X_val)[:, 1]
        auc = roc_auc_score(y_val, y_pred)

        mlflow.log_params({"n_estimators": n_estimators, "max_depth": max_depth})
        mlflow.log_metric("auc_roc", auc)
        mlflow.xgboost.log_model(model, "model")

        model_uri = f"runs:/{run.info.run_id}/model"

    return namedtuple("Output", ["model_uri", "run_id", "auc_roc"])(model_uri, run.info.run_id, auc)


def evaluate_model(
    auc_roc: float,
    min_threshold: float = 0.92,
) -> NamedTuple("Output", [("approved", bool), ("reason", str)]):
    """Quality gate — only promote models above AUC threshold."""
    from collections import namedtuple
    approved = auc_roc >= min_threshold
    reason = (
        f"AUC {auc_roc:.4f} >= {min_threshold} — approved"
        if approved
        else f"AUC {auc_roc:.4f} < {min_threshold} — rejected"
    )
    return namedtuple("Output", ["approved", "reason"])(approved, reason)


def register_model(
    model_uri: str,
    approved: bool,
    model_name: str,
    mlflow_uri: str,
) -> NamedTuple("Output", [("model_version", str), ("stage", str)]):
    """Register approved model to MLflow Model Registry."""
    import mlflow
    from mlflow.tracking import MlflowClient
    from collections import namedtuple

    if not approved:
        raise ValueError("Model not approved — skipping registration")

    mlflow.set_tracking_uri(mlflow_uri)
    client = MlflowClient()

    result = mlflow.register_model(model_uri, model_name)
    version = result.version

    client.transition_model_version_stage(
        name=model_name, version=version, stage="Staging"
    )

    return namedtuple("Output", ["model_version", "stage"])(str(version), "Staging")


def deploy_model(
    model_name: str,
    model_version: str,
    s3_bucket: str,
    kserve_namespace: str,
) -> str:
    """Update KServe InferenceService to point at new model version."""
    from kubernetes import client as k8s_client, config as k8s_config

    k8s_config.load_incluster_config()
    custom_api = k8s_client.CustomObjectsApi()

    patch = {
        "spec": {
            "predictor": {
                "sklearn": {
                    "storageUri": f"s3://{s3_bucket}/{model_name}/{model_version}/"
                }
            }
        }
    }

    custom_api.patch_namespaced_custom_object(
        group="serving.kserve.io",
        version="v1beta1",
        namespace=kserve_namespace,
        plural="inferenceservices",
        name=model_name.replace("_", "-"),
        body=patch,
    )

    return f"Deployed {model_name} v{model_version} to KServe ({kserve_namespace})"


@dsl.pipeline(
    name="fraud-detection-training",
    description="Train → Evaluate → Register → Deploy fraud detection model",
)
def fraud_detection_pipeline(
    data_path: str = "s3://ml-data-prod/fraud/latest/train.parquet",
    experiment_name: str = "fraud-detection",
    model_name: str = "fraud_detection",
    n_estimators: int = 200,
    max_depth: int = 8,
    min_auc_threshold: float = 0.92,
):
    validate_op = create_component_from_func(validate_data)(
        data_path=data_path, min_rows=50000
    )

    train_op = create_component_from_func(train_model)(
        data_path=validate_op.outputs["validated_path"],
        experiment_name=experiment_name,
        mlflow_uri=MLFLOW_URI,
        n_estimators=n_estimators,
        max_depth=max_depth,
    ).after(validate_op)

    eval_op = create_component_from_func(evaluate_model)(
        auc_roc=train_op.outputs["auc_roc"],
        min_threshold=min_auc_threshold,
    ).after(train_op)

    with dsl.Condition(eval_op.outputs["approved"] == "True", name="model-approved"):
        register_op = create_component_from_func(register_model)(
            model_uri=train_op.outputs["model_uri"],
            approved=eval_op.outputs["approved"],
            model_name=model_name,
            mlflow_uri=MLFLOW_URI,
        )

        create_component_from_func(deploy_model)(
            model_name=model_name,
            model_version=register_op.outputs["model_version"],
            s3_bucket=S3_BUCKET,
            kserve_namespace=KSERVE_NAMESPACE,
        ).after(register_op)


if __name__ == "__main__":
    kfp.compiler.Compiler().compile(
        pipeline_func=fraud_detection_pipeline,
        package_path="fraud_detection_pipeline.yaml",
    )
    print("Pipeline compiled → fraud_detection_pipeline.yaml")
    print("Upload to Kubeflow UI or run:")
    print("  kfp run submit -f fraud_detection_pipeline.yaml")
