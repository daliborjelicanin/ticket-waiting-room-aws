"""System topology as built (Phase 2, Terraform) with official AWS icons, for the README.

A mirror of docs/architecture.md §1, whose Mermaid stays the source of truth. Regenerate after
any change there:

    docker run --rm -v "$PWD:/out" gtramontina/diagrams:0.23.4 docs/diagrams/architecture.py
"""
from diagrams import Cluster, Diagram, Edge
from diagrams.aws.compute import ECR, ECS, Lambda
from diagrams.aws.database import Dynamodb, ElastiCache, RDS
from diagrams.aws.engagement import SES
from diagrams.aws.integration import Eventbridge, SNS, SQS, StepFunctions
from diagrams.aws.management import Cloudtrail, Cloudwatch
from diagrams.aws.network import ALB, APIGateway, Endpoint, InternetGateway, NATGateway
from diagrams.aws.security import KMS, Cognito, Guardduty, SecretsManager, WAF
from diagrams.aws.storage import S3
from diagrams.onprem.client import Users

GRAPH = {
    "fontsize": "22",
    "fontname": "Sans-Serif",
    "labelloc": "t",
    "pad": "0.6",
    "nodesep": "0.45",
    "ranksep": "1.3",
    "splines": "spline",
}
NODE = {"fontsize": "13", "fontname": "Sans-Serif"}
EDGE = {"fontsize": "11", "fontname": "Sans-Serif"}
SESSION = {"bgcolor": "#FFF4E5", "pencolor": "#E8A33D", "style": "dashed,rounded"}

with Diagram(
    "ticket-waiting-room on AWS — as built (Terraform, eu-central-1)\n"
    "dashed orange = session stack (by the hour), everything else = foundation",
    filename="docs/diagrams/architecture",
    outformat="png",
    show=False,
    direction="LR",
    graph_attr=GRAPH,
    node_attr=NODE,
    edge_attr=EDGE,
):
    buyer = Users("buyers (browser)")
    cognito = Cognito("Cognito user pool\nbuyers + M2M\n(ticketing/ops)")

    with Cluster("Regional edge"):
        with Cluster("session", graph_attr=SESSION):
            waf = WAF("WAF on queue join + purchase\nflood-guard · credential-guard\nBot Control · anonymous IP")
        apigw = APIGateway("API Gateway REST\nREGIONAL\nstage 'dev' (session)")
        wsapi = APIGateway("API Gateway WebSocket\n$connect throttled,\nno Lambda")

    with Cluster("Own VPC — 3 AZs, three subnet tiers, per-service SGs"):
        igw = InternetGateway("IGW")
        with Cluster("public subnets"):
            with Cluster("session", graph_attr=SESSION):
                nat = NATGateway("zonal NAT Gateway\nAZ a")
        with Cluster("private app subnets (EKS-tagged)"):
            with Cluster("session", graph_attr=SESSION):
                alb = ALB("internal ALB\nvia VPC Link v2")
                with Cluster("ECS Fargate ARM64 — base 1 on-demand + Spot"):
                    waiting = ECS("waiting-room")
                    seats = ECS("seat-inventory")
                    checkout = ECS("checkout-payment")
                    issuance = ECS("ticket-issuance")
                    notify = ECS("notification")
                    migrate = ECS("migration task\n(one-off per deploy)")
                    reconcile = ECS("reconciliation task\n(before every destroy)")
        with Cluster("isolated db subnets — no route out"):
            with Cluster("session", graph_attr=SESSION):
                valkey = ElastiCache("Valkey t4g.micro\nTLS in transit")
                rds = RDS("Postgres t4g.micro\nprivate, CMK\none role per service")
                secret = SecretsManager("RDS secrets")
        endpoints = Endpoint("gateway endpoints\nS3 + DynamoDB\n(free)")

    with Cluster("Regional data and messaging"):
        ddb = Dynamodb("DynamoDB\nseat-inventory\n+ connections")
        s3 = S3("S3 QR bucket")
        queues = SQS("SQS queues + DLQs")
        topic = SNS("purchase-confirmed")
        kms = KMS("KMS CMK")

    with Cluster("Orchestration and functions"):
        with Cluster("session", graph_attr=SESSION):
            saga = StepFunctions("checkout-saga")
            scheduler = Eventbridge("hold cleanup\nschedule")
        lambdas = Lambda("3 Lambdas ARM64\nhold-cleanup · QR\n· admission notifier")

    ecr = ECR("ECR\nimages by digest")
    ops = Cloudwatch("CloudWatch\nalarms → email")
    with Cluster("Account baseline"):
        trail = Cloudtrail("CloudTrail\n+ security alerts")
        guard = Guardduty("GuardDuty")
    ses = SES("SES")

    buyer >> Edge(label="sign in") >> cognito
    buyer >> Edge(label="Bearer token") >> waf >> apigw
    buyer >> Edge(label="wss") >> wsapi >> Edge(label="$connect / $disconnect") >> ddb
    apigw >> Edge(label="private integration") >> alb
    alb >> [waiting, seats, checkout, issuance]
    apigw >> Edge(label="StartExecution ↔ http:invoke", dir="both") >> saga

    waiting >> valkey
    seats >> Edge(label="conditional writes") >> endpoints >> ddb
    issuance >> Edge(label="presign") >> endpoints >> s3
    [checkout, issuance, migrate] >> rds
    reconcile >> Edge(label="SOLD = PAID = tickets", style="dashed") >> rds
    rds - Edge(style="dotted") - secret
    kms >> Edge(style="dotted", label="encrypts") >> [rds, s3, queues]

    saga >> [queues, topic]
    queues >> [issuance, notify, lambdas]
    topic >> queues
    lambdas >> Edge(label="QR render") >> s3
    notify >> ses
    scheduler >> lambdas

    [waiting, notify] >> Edge(label="via NAT: SQS/SNS/Logs/JWKS", style="dashed", color="#E8A33D") >> nat >> igw
    ecr >> Edge(label="layers via S3 endpoint", style="dashed") >> seats
    [queues, saga, alb] >> Edge(style="dotted") >> ops
    [trail, guard] >> Edge(style="dotted") >> ops
