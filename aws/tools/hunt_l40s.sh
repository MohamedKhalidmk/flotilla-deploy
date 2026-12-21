#!/bin/bash
# The L40S hunt (2026-12-12): every INTERVAL seconds, ask for an on-demand capacity reservation for one L40S in each
# candidate zone, in order: g6e.xlarge in us-east-1, us-west-2 and us-east-2, then g6e.2xlarge in us-east-1. A
# refused request (no capacity, quota) costs nothing. The first one granted holds the GPU (billed like the
# instance, at the on-demand price) until the instance launches into it (the reservation is "open", so an instance
# of that type in that zone uses it); it ends by itself after END_MIN minutes in any case, and tools/launch_l40s.sh
# cancels it once the instance runs. Prints FOUND <region> <zone> <type> <profile> <reservation id> and exits 0;
# exits 2 when the AWS sign-in has expired (someone has to sign in again).
#     INTERVAL=600 END_MIN=90 tools/hunt_l40s.sh
set -u
INTERVAL=${INTERVAL:-600}
END_MIN=${END_MIN:-90}
CANDIDATES=(
  "us-east-1 g6e.xlarge l40s"
  "us-west-2 g6e.xlarge l40s"
  "us-east-2 g6e.xlarge l40s"
  "us-east-1 g6e.2xlarge l40s2x"
)
ZONES=()     # bash 3.2 (macOS): no associative arrays; ZONES[i] goes with CANDIDATES[i]
for c in "${CANDIDATES[@]}"; do
  read -r region type _ <<<"$c"
  ZONES+=("$(aws --region "$region" ec2 describe-instance-type-offerings --location-type availability-zone \
    --filters Name=instance-type,Values="$type" --query 'InstanceTypeOfferings[].Location' --output text | tr '\t' '\n' | sort | tr '\n' ' ')")
done
round=0
while true; do
  round=$((round + 1))
  end=$(date -u -v+"${END_MIN}"M +%Y-%m-%dT%H:%M:%SZ)
  for i in "${!CANDIDATES[@]}"; do
    read -r region type profile <<<"${CANDIDATES[$i]}"
    for az in ${ZONES[$i]}; do
      out=$(aws --region "$region" ec2 create-capacity-reservation --instance-type "$type" \
        --instance-platform Linux/UNIX --availability-zone "$az" --instance-count 1 --instance-match-criteria open \
        --end-date-type limited --end-date "$end" \
        --tag-specifications "ResourceType=capacity-reservation,Tags=[{Key=Project,Value=flotilla-l40s}]" \
        --query 'CapacityReservation.CapacityReservationId' --output text 2>&1)
      if [[ $out == cr-* ]]; then
        echo "FOUND $region $az $type $profile $out (round $round, $(date -u +%H:%M:%S) UTC; ends by itself at $end)"
        exit 0
      fi
      why=$(echo "$out" | grep -oE 'InsufficientInstanceCapacity|InstanceLimitExceeded|VcpuLimitExceeded|ReservationCapacityExceeded|Unsupported|InvalidParameterValue|ExpiredToken|UnauthorizedOperation|[A-Za-z]+Exception' | head -1)
      case "$out" in
        *ExpiredToken*|*"Unable to locate credentials"*|*"aws login"*|*"Token has expired"*|*"session has expired"*)
          echo "$(date -u +%H:%M:%S) AWS sign-in expired: $(echo "$out" | head -c 300)"; exit 2 ;;
      esac
      echo "$(date -u +%H:%M:%S) round $round $region $az $type: ${why:-$(echo "$out" | head -c 200)}"
    done
  done
  sleep "$INTERVAL"
done
