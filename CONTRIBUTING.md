# Contributing

## How to contribute

1. Fork the repo
2. Create a feature branch: `git checkout -b feat/your-feature`
3. Make changes with clear comments explaining *why*, not just *what*
4. Test against dev environment before PR
5. Open a PR with a clear description of what changed and why

## Code standards

- All Terraform must pass `terraform fmt` and `tflint`
- All Kubernetes YAML must pass `kubeval`
- All Python must pass `black` and `flake8`
- Every new feature needs a corresponding runbook in `docs/runbooks/`

## Runbook requirement

If you add a new component or failure mode, add a runbook. The format:
- What are the symptoms?
- Step-by-step diagnosis
- Fix
- Prevention

## Questions

Open a GitHub Issue or Discussion.
