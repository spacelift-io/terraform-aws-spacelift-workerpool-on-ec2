# Workerpool with Autoscaler

This example demonstrates how to deploy a worker pool with an autoscaler Lambda function.

## Autoscaler version

`autoscaling_configuration.version` defaults to `stable`, a release tag pinned by this module. Use a specific tag to control upgrades or set `latest` to look up the newest public release during planning.

For `latest` without a custom S3 package, the module reads [the public `latest.txt` release asset](https://github.com/spacelift-io/ec2-workerpool-autoscaler/releases/latest/download/latest.txt). The lookup requires no GitHub credentials. If the asset is unavailable, use `stable` or a specific tag.

## Upgrading an existing lookup

If the old autoscaler lookup still requires `hashicorp/external` during init, use `terraform state list` or `tofu state list` to find the address ending in `data.external.github_auth_header[0]` under the autoscaler module. Use `state rm` with that full address, then retry init. This entry caches a lookup result, so removing it leaves the Lambda and worker pool in place.
