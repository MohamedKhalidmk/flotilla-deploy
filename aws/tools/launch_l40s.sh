#!/bin/bash
# Brings up the L40S stack into a granted capacity reservation (from tools/hunt_l40s.sh), then cancels the
# reservation once the instance runs (a running instance keeps its host; an unused reservation would bill on).
# Writes terraform/l40s.tfvars from l40s.tfvars.example plus the zone and profile. Run from aws/:
#     tools/launch_l40s.sh us-east-1 us-east-1a l40s cr-0123456789abcdef0
set -eu -o pipefail
region=$1 az=$2 profile=$3 cr=$4
cd "$(dirname "$0")/.."
{ cat terraform/l40s.tfvars.example
  printf 'region            = "%s"\navailability_zone = "%s"\ngpu_profile       = "%s"\n' "$region" "$az" "$profile"
} > terraform/l40s.tfvars
eval "$(aws configure export-credentials --format env 2>/dev/null)"
cidr="$(curl -s https://checkip.amazonaws.com)/32"
TF_WORKSPACE=l40s terraform -chdir=terraform apply -auto-approve -input=false -no-color -var-file=l40s.tfvars \
  -var "ssh_allowed_cidr=$cidr" | grep -E "Apply complete|Error|error|instance_id|public_ip" || true
id=$(TF_WORKSPACE=l40s terraform -chdir=terraform output -raw instance_id)
aws --region "$region" ec2 wait instance-running --instance-ids "$id"
aws --region "$region" ec2 cancel-capacity-reservation --capacity-reservation-id "$cr" --query Return --output text \
  | sed "s/^/reservation $cr cancelled: /"
ip=$(aws --region "$region" ec2 describe-instances --instance-ids "$id" \
  --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
echo "L40S up: $id in $az at $ip"
