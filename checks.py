"""Assertions run against the mocked AWS account after `terraform apply` (see local-test.sh)."""
import json
import os

import boto3

EP = os.environ.get("AWS_ENDPOINT_URL")  # unset = real AWS
OUT = {k: v["value"] for k, v in json.load(open(os.environ["TF_OUTPUTS"])).items()}
ec2 = boto3.client("ec2", endpoint_url=EP)
s3 = boto3.client("s3", endpoint_url=EP)
iam = boto3.client("iam", endpoint_url=EP)
PASSED = []


def check(name, cond, detail=""):
    if not cond:
        raise SystemExit(f"FAIL: {name} {detail}")
    PASSED.append(name)
    print(f"PASS: {name}" + (f" ({detail})" if detail else ""))

pc = ec2.describe_vpc_peering_connections(VpcPeeringConnectionIds=[OUT["peering_id"]])["VpcPeeringConnections"][0]
check("peering connection is active", pc["Status"]["Code"] == "active", pc["Status"]["Code"])
check("peering links VPC 1 and VPC 2", {pc["RequesterVpcInfo"]["VpcId"], pc["AccepterVpcInfo"]["VpcId"]} == set(OUT["vpc_ids"].values()))
cidr = {"1": "10.1.0.0/16", "2": "10.2.0.0/16"}
for k, other in (("1", "2"), ("2", "1")):
    rt = ec2.describe_route_tables(Filters=[{"Name": "association.subnet-id", "Values": [OUT["subnet_ids"][k]]}])["RouteTables"][0]
    check(f"VPC {k} routes {cidr[other]} via the peering connection",
          any(r.get("DestinationCidrBlock") == cidr[other] and r.get("VpcPeeringConnectionId") == OUT["peering_id"] for r in rt["Routes"]))
import ipaddress
check("instance 1 IP is inside VPC 1", ipaddress.ip_address(OUT["instance_private_ips"]["1"]) in ipaddress.ip_network(cidr["1"]))
check("instance 2 IP is inside VPC 2", ipaddress.ip_address(OUT["instance_private_ips"]["2"]) in ipaddress.ip_network(cidr["2"]))

fl = ec2.describe_flow_logs(FlowLogIds=[OUT["flow_log_id"]])["FlowLogs"][0]
check("flow log captures ALL traffic for VPC 1", fl["TrafficType"] == "ALL" and fl["ResourceId"] == OUT["vpc_ids"]["1"])
check("flow log delivers to the CloudWatch log group", fl.get("LogGroupName") == OUT["log_group"] or OUT["log_group"] in fl.get("LogDestination", ""), fl.get("LogDestination", fl.get("LogGroupName")))
pol = iam.get_role_policy(RoleName="NextWorkVPCFlowLogsRole", PolicyName="NextWorkVPCFlowLogsPolicy")["PolicyDocument"]
check("IAM policy scoped to the flow-log group only", all(OUT["log_group"] in s["Resource"] for s in pol["Statement"]))
from analyze_flow_logs import analyze, parse
res = analyze(parse(open("sample-flow-logs.txt")))
check("analyzer parses sample records (NODATA skipped)", res["records"] == 8, str(res["records"]))
check("analyzer finds 3 rejected probes (RDP/telnet)", res["rejected"] == 3, str(res["rejected_by_port"]))
check("analyzer sees accepted ICMP from the peer VPC", res["peer_icmp_accepted"] == 1)

print(f"ALL {len(PASSED)} CHECKS PASSED")
