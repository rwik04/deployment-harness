#!/usr/bin/env bash
#
# tf.sh — wrapper for the multi-cluster `infra/cluster` Terraform root.
#
# Sets the AWS credential env the S3 backend needs (it can't read the
# `aws login` cache, so it relies on the `terraform` profile's
# credential_process — see README), then runs terraform for ONE cluster with
# its own TF_DATA_DIR + backend-config + var-file, so the two cluster states
# can never cross.
#
# Usage:  ./tf.sh <finaiance|demo> <command> [extra terraform args...]
#
# Examples:
#   ./tf.sh finaiance init
#   ./tf.sh finaiance plan
#   ./tf.sh finaiance apply
#   ./tf.sh demo plan -target=module.eks
#
set -euo pipefail

# Resolve relative to this script so backends/ and envs/ always match.
cd "$(dirname "${BASH_SOURCE[0]}")"

cluster="${1:-}"
cmd="${2:-}"

if [[ -z "$cluster" || -z "$cmd" ]]; then
  echo "Usage: $0 <finaiance|demo> <command> [terraform args...]" >&2
  exit 2
fi
shift 2

case "$cluster" in
  finaiance|demo) ;;
  *) echo "Unknown cluster '$cluster' (expected: finaiance | demo)" >&2; exit 2 ;;
esac

# The S3 backend needs the `terraform` profile's credential_process, which the
# SDK only reads when AWS_SDK_LOAD_CONFIG=1 lets it parse ~/.aws/config.
export AWS_PROFILE="${AWS_PROFILE:-terraform}"
export AWS_SDK_LOAD_CONFIG=1
export TF_DATA_DIR=".terraform.${cluster}"

# Attach the right per-cluster flag for the command.
args=("$cmd")
needs_aws=1
case "$cmd" in
  init)
    args+=(-backend-config="backends/${cluster}.s3.tfbackend")
    ;;
  apply)
    # -var-file only when applying config directly, not a saved plan file.
    if [[ $# -eq 0 || "${1:-}" == -* ]]; then
      args+=(-var-file="envs/${cluster}.tfvars")
    fi
    ;;
  plan|destroy|refresh|import|console)
    args+=(-var-file="envs/${cluster}.tfvars")
    ;;
  fmt|validate|version|providers)
    needs_aws=0
    ;;
esac
args+=("$@")

# Fail fast with a clear message if the login session expired.
if [[ "$needs_aws" == 1 ]] && ! aws sts get-caller-identity >/dev/null 2>&1; then
  echo "AWS session invalid for profile '$AWS_PROFILE' — refresh your login and retry." >&2
  exit 1
fi

echo ">> cluster=$cluster  profile=$AWS_PROFILE  TF_DATA_DIR=$TF_DATA_DIR"
echo ">> terraform ${args[*]}"
exec terraform "${args[@]}"
