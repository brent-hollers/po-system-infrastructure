# Project Structure

```
po-system-infrastructure/
├── .github/
│   └── workflows/
│       └── deploy-frontend.yml       # CI/CD: build dashboard, sync form + dashboard to S3
├── dashboard/                        # New staff dashboard (Vite + React + TS), served at /dashboard/
│   └── src/                          # App, Google Sign-In, dashboard-api client
├── db/
│   ├── migrations/                   # dbmate SQL migrations (local + RDS)
│   ├── tests/                        # pgTAP database tests
│   ├── fixtures/                     # Hand-run SQL for manual smoke tests
│   ├── test.ps1 / test.sh            # One command: throwaway Postgres → migrate → test
│   └── migrate-rds.ps1               # Apply migrations (or run a SQL file) on RDS via SSM tunnel
├── diagrams/
│   ├── generate_diagrams.py          # Python script to render architecture diagrams
│   ├── requirements.txt
│   └── output/                       # Generated PNG/SVG diagrams (git-ignored)
├── frontend/
│   └── index.html                    # Single-page app shell (Google Sign-In, PO form)
├── infrastructure/
│   ├── backend.tf                    # Remote state (S3 + DynamoDB)
│   ├── main.tf                       # Root module — wires all child modules
│   ├── outputs.tf
│   ├── variables.tf
│   ├── bootstrap/
│   │   └── main.tf                   # One-time: creates state bucket & lock table
│   └── modules/
│       ├── cicd/                     # IAM role + S3 deploy policy for GitHub Actions
│       ├── database/                 # RDS Postgres, DB security group, Secrets Manager credentials
│       ├── compute/                  # EC2 (n8n), security groups, IAM instance profile
│       ├── dns/                      # Route 53 records
│       ├── frontend/                 # S3 bucket + CloudFront distribution
│       ├── load_balancer/            # ALB, target group, listeners, HTTPS cert
│       ├── monitoring/               # CloudWatch dashboards, alarms, SNS topics
│       └── networking/               # VPC, public/private subnets, NAT gateway, IGW
└── workflows/
    ├── README.md                     # How to import/export n8n workflows
    ├── po-approval-workflow.json     # n8n workflow: 3-stage PO approval
    ├── Dashboard - Verify Sign-In.json  # Sub-workflow: Google token check + role lookup
    └── Dashboard API - Me.json       # Webhook: dashboard-api/me
```
