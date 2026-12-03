#!/usr/bin/env bash
# Real-AWS evidence: SSH into the VPC 1 instance (EC2 Instance Connect, throwaway key) and
# ping the VPC 2 instance's PRIVATE IP across the peering connection.
set -u
source "$(dirname "$0")/eic.sh"
OUT=$TF_OUTPUTS
I1=$(aws ec2 describe-instances --filters "Name=tag:Name,Values=Instance - NextWork VPC 1" Name=instance-state-name,Values=running,pending --query 'Reservations[0].Instances[0].InstanceId' --output text)
IP2=$(jq -r '.instance_private_ips.value["2"]' $OUT)
echo "--- peering connection status"
aws ec2 describe-vpc-peering-connections --vpc-peering-connection-ids $(jq -r .peering_id.value $OUT) --query 'VpcPeeringConnections[0].[Status.Code,RequesterVpcInfo.CidrBlock,AccepterVpcInfo.CidrBlock]' --output text
wait_ssh $I1 || exit 1
echo "--- from VPC 1 instance: ping VPC 2 instance private IP $IP2"
eic_ssh $I1 "hostname; ping -c 4 -W 2 $IP2 | tail -2"
echo "--- generate some extra traffic (a few more pings + a rejected probe on port 3389 from the internet side)"
eic_ssh $I1 "ping -c 10 -i 0.5 -W 2 $IP2 >/dev/null; echo done"
timeout 5 bash -c "echo > /dev/tcp/$(_pubip $I1)/3389" 2>/dev/null; true
LG=$(jq -r .log_group.value $OUT)
echo "--- waiting for flow-log records in CloudWatch log group $LG (aggregation interval 60s)"
for i in $(seq 15); do   # up to ~5 min
  n=$(aws logs filter-log-events --log-group-name $LG --query 'events[].message' --output text | tr '\t' '\n' | grep -c . )
  [ "$n" -gt 20 ] && break; sleep 20
done
aws logs filter-log-events --log-group-name $LG --query 'events[].message' --output text | tr '\t' '\n' > /tmp/flow-real.txt
echo "records fetched: $(wc -l < /tmp/flow-real.txt)"
echo "--- sample of real records"
grep -E "10\.2\." /tmp/flow-real.txt | head -5
echo "--- analyze_flow_logs.py on the REAL records"
python3 analyze_flow_logs.py /tmp/flow-real.txt
