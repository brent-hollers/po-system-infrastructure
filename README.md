# St. Mary's Academy — Purchase Order Management System

Infrastructure-as-code for the St. Mary's Academy PO Management System.

## Architecture

- **Frontend**: Static site (S3 + CloudFront) with Google Sign-In (staff only): the current request form at `/` and the new dashboard at `/dashboard/` — see [dashboard/README.md](dashboard/README.md)
- **Workflow Engine**: n8n on EC2 in a private subnet
- **Database**: RDS Postgres 17 in a private subnet, reachable only from n8n — see [db/README.md](db/README.md)
- **Load Balancer**: Application Load Balancer (ALB)
- **Monitoring**: CloudWatch dashboards and alarms
- **IaC**: Terraform (modular)

## Database tests and migrations

With Docker running, one command starts a throwaway Postgres, applies every migration and runs the test suite:

```powershell
./db/test.ps1
```

To apply the same migrations to RDS, connect n8n, or restore from backup, see [db/README.md](db/README.md).

## Approval Flow

1. **Department Head** — reviews and approves/rejects the PO request
2. **Principal** — secondary approval
3. **Finance** — final approval; triggers downstream delivery of approved PO

## Repository Structure

See [PROJECT_STRUCTURE.MD](PROJECT_STRUCTURE.MD) for a full breakdown.

## More details coming soon!
