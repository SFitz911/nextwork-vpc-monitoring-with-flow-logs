#!/usr/bin/env python3
"""Analyze VPC Flow Log records (default v2 format), like the guide's CloudWatch Logs Insights queries:
top talkers, rejected traffic, and traffic between the peered VPCs."""
import collections
import ipaddress
import sys

FIELDS = "version account_id interface_id srcaddr dstaddr srcport dstport protocol packets bytes start end action log_status".split()
PROTO = {"1": "ICMP", "6": "TCP", "17": "UDP"}


def parse(lines):
    for line in lines:
        parts = line.split()
        if len(parts) == len(FIELDS) and parts[0] == "2":
            r = dict(zip(FIELDS, parts))
            if r["log_status"] == "OK":
                r["bytes"], r["packets"] = int(r["bytes"]), int(r["packets"])
                yield r


def analyze(records, peer_cidr="10.2.0.0/16"):
    recs = list(records)
    net = ipaddress.ip_network(peer_cidr)
    top = collections.Counter()
    for r in recs:
        top[r["srcaddr"]] += r["bytes"]
    rejected = [r for r in recs if r["action"] == "REJECT"]
    rej_by_port = collections.Counter((PROTO.get(r["protocol"], r["protocol"]), r["dstport"]) for r in rejected)
    peer = [r for r in recs if ipaddress.ip_address(r["srcaddr"]) in net]
    return {"records": len(recs), "top_talkers": top.most_common(5), "rejected": len(rejected),
            "rejected_by_port": rej_by_port.most_common(5), "from_peer_vpc": len(peer),
            "peer_icmp_accepted": sum(1 for r in peer if r["protocol"] == "1" and r["action"] == "ACCEPT")}


if __name__ == "__main__":
    res = analyze(parse(open(sys.argv[1]) if len(sys.argv) > 1 else sys.stdin))
    for k, v in res.items():
        print(f"{k:20} {v}")
