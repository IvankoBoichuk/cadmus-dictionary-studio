#!/usr/bin/env bash
# Runs a one-off ECS task, waits for it to stop and exits with its container
# exit code. Run from infrastructure/aws after `terraform apply`.
#
#   scripts/run-task.sh db-bootstrap
#   scripts/run-task.sh migrate
#   scripts/run-task.sh worker python -m cadmus_worker.sync_geography
set -euo pipefail

family="${1:?usage: $0 <db-bootstrap|migrate|worker> [worker-command...]}"
shift

cluster="$(terraform output -raw cluster_name)"
network="$(terraform output -raw run_task_network_configuration)"
overrides='{}'

if [[ "$family" == "worker" ]]; then
  [[ $# -gt 0 ]] || { echo "worker needs a command, e.g. python -m cadmus_worker.sync_geography" >&2; exit 2; }
  network="$(terraform output -raw worker_run_task_network_configuration)"
  overrides="$(jq -cn --args '{containerOverrides: [{name: "worker", command: $ARGS.positional}]}' "$@")"
fi

task_arn="$(aws ecs run-task \
  --cluster "$cluster" \
  --launch-type FARGATE \
  --task-definition "${cluster}-${family}" \
  --network-configuration "$network" \
  --overrides "$overrides" \
  --query 'tasks[0].taskArn' --output text)"

echo "Started $task_arn; waiting for it to stop..."
aws ecs wait tasks-stopped --cluster "$cluster" --tasks "$task_arn"

read -r exit_code reason < <(aws ecs describe-tasks --cluster "$cluster" --tasks "$task_arn" \
  --query 'tasks[0].[containers[0].exitCode, stoppedReason]' --output text)

echo "Exit code: $exit_code ($reason)"
echo "Logs: CloudWatch log group /ecs/${cluster}/$([[ $family == worker ]] && echo worker || echo migration)"
[[ "$exit_code" == "0" ]]
