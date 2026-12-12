# How-To: Ingest AWS CloudTrail and S3 Logs (`Splunk_TA_aws`)

This guide shows how to deploy the **Splunk Add-on for AWS (`Splunk_TA_aws`)** in `splunk-lab` to ingest **AWS CloudTrail** logs and **generic S3 log files** using the recommended **SQS-Based S3** input pattern, without storing static AWS keys in Git.

---

## Architecture in `splunk-lab`

### 1. Why You Need a Heavy Forwarder (HF)
`Splunk_TA_aws` uses Python modular inputs (`boto3`) to poll SQS and read S3 objects:
- **Universal Forwarders cannot run it** (UFs do not include Python).
- **Do not run collection inputs on Indexers or Search Heads** (causes duplicate ingestion across cluster peers and impacts search/indexing performance).
- **Use a dedicated Heavy Forwarder** (full Splunk Enterprise configured to forward to the indexer cluster on port `9997`, managed as a deployment client of `ds01`).

### 2. Multi-Tier Placement

| Tier | Repo Directory | What Goes Here |
|---|---|---|
| **Heavy Forwarder** | `apps/deployment-apps/Splunk_TA_aws/` + `apps/deployment-apps/org_aws_inputs/` | Unmodified vendor TA + our `inputs.conf` (and `org_all_forwarder_outputs` to send data to indexers) |
| **Indexers** | `apps/manager-apps/org_all_indexes/` | Index definitions (`aws_cloudtrail`, `aws_s3`) with `repFactor = auto` |
| **Search Heads** | `apps/shcluster-apps/Splunk_TA_aws/` | Unmodified vendor TA for search-time field extractions, CIM mappings, and lookups |

### 3. Isolated VPC & Zero-Secrets Authentication
Because `splunk-lab` runs in an isolated AWS VPC and **secrets are never committed to Git**:
- **Use an EC2 IAM Instance Profile** attached to the Heavy Forwarder (`aws_iam_role = auto` / IAM role auth) instead of static AWS Access Keys.
- **Ensure VPC Endpoints exist** in the lab VPC so the HF can reach AWS APIs privately without internet egress:
  - **S3 Gateway Endpoint** (`com.amazonaws.<region>.s3`)
  - **SQS Interface Endpoint** (`com.amazonaws.<region>.sqs`)
  - **STS Interface Endpoint** (`com.amazonaws.<region>.sts`) — needed if assuming a cross-account IAM role.

---

## AWS Prerequisites (One-Time Setup in AWS)

Before configuring Splunk, the AWS/platform team configures:

1. **S3 Bucket Event Notification → SQS Queue:**
   - Create an SQS Standard queue (e.g., `splunk-cloudtrail-ingest` and/or `splunk-s3-logs-ingest`) with a visibility timeout of at least `300` seconds and a Dead-Letter Queue (DLQ).
   - Add an S3 Event Notification on the CloudTrail / log bucket (`s3:ObjectCreated:*`) targeting the SQS queue.
2. **IAM Role (EC2 Instance Profile) attached to the Heavy Forwarder** with least-privilege permissions:
   - `sqs:ReceiveMessage`, `sqs:DeleteMessage`, `sqs:GetQueueAttributes`, `sqs:GetQueueUrl`, `sqs:ChangeMessageVisibility` on the target SQS queue(s).
   - `s3:GetObject`, `s3:ListBucket` on the target S3 bucket(s).
   - `kms:Decrypt` on the KMS key if the S3 bucket uses SSE-KMS encryption.

---

## Step 1 — Define the AWS Indexes (`apps/manager-apps/`)

Edit `apps/manager-apps/org_all_indexes/default/indexes.conf` and add the target indexes:

```ini
[aws_cloudtrail]
homePath = $SPLUNK_DB/aws_cloudtrail/db
coldPath = $SPLUNK_DB/aws_cloudtrail/colddb
thawedPath = $SPLUNK_DB/aws_cloudtrail/thaweddb
repFactor = auto
maxTotalDataSizeMB = 20480
frozenTimePeriodInSecs = 7776000

[aws_s3]
homePath = $SPLUNK_DB/aws_s3/db
coldPath = $SPLUNK_DB/aws_s3/colddb
thawedPath = $SPLUNK_DB/aws_s3/thaweddb
repFactor = auto
maxTotalDataSizeMB = 20480
frozenTimePeriodInSecs = 2592000
```

> `scripts/check-apps.py` fails `./lab validate` if any `inputs.conf` references an index not defined in `apps/manager-apps/`.

---

## Step 2 — Add the Unmodified Vendor `Splunk_TA_aws`

On your MacBook (which has internet access):

1. Download **Splunk Add-on for Amazon Web Services** (`Splunk_TA_aws`) from Splunkbase.
2. Unpack it and confirm there is no `local/` directory inside.
3. Copy the clean `Splunk_TA_aws/` directory to **both**:
   - `apps/deployment-apps/Splunk_TA_aws/` (for the Heavy Forwarder)
   - `apps/shcluster-apps/Splunk_TA_aws/` (for the Search Head Cluster)

> **Never edit files inside `Splunk_TA_aws/default/`.** Keep all lab-specific inputs in a separate `org_aws_inputs` companion app so future TA upgrades are a clean drop-in replacement.

---

## Step 3 — Create the Companion Input App (`apps/deployment-apps/org_aws_inputs/`)

```bash
mkdir -p apps/deployment-apps/org_aws_inputs/default
```

### 3a. `default/app.conf` (required)

```ini
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org AWS inputs

[launcher]
author = Splunk lab
version = 0.1.0
description = SQS-based S3 inputs for AWS CloudTrail and S3 log buckets
```

### 3b. `default/inputs.conf` (SQS-Based S3 — Recommended)

SQS-Based S3 is event-driven, avoids expensive `ListBucket` polling, and scales safely if you add more Heavy Forwarders later.

```ini
# 1. AWS CloudTrail via SQS-Based S3
[aws_sqs_based_s3://cloudtrail_lab]
aws_account = EC2_Instance_Profile
aws_iam_role =
index = aws_cloudtrail
interval = 300
s3_file_decoder = CloudTrail
sourcetype = aws:cloudtrail
sqs_batch_size = 10
sqs_queue_region = us-east-1
sqs_queue_url = https://sqs.us-east-1.amazonaws.com/123456789012/splunk-cloudtrail-ingest
disabled = 0

# 2. Generic S3 log files (e.g., ALB, VPC Flow, or custom app logs) via SQS-Based S3
[aws_sqs_based_s3://s3_app_logs]
aws_account = EC2_Instance_Profile
aws_iam_role =
index = aws_s3
interval = 300
s3_file_decoder = CustomLogs
sourcetype = aws:s3:custom
sqs_batch_size = 10
sqs_queue_region = us-east-1
sqs_queue_url = https://sqs.us-east-1.amazonaws.com/123456789012/splunk-s3-logs-ingest
disabled = 0
```

**Notes on `s3_file_decoder`:**
- `CloudTrail` — unpacks the `Records[]` array from CloudTrail JSON `.gz` files into individual Splunk events.
- `CustomLogs` — ingests generic line-delimited or JSON log files from S3 (also supports `S3AccessLogs`, `CloudFrontAccessLogs`, `ELBAccessLogs`, `Config`).
- **`aws_account`:** Matches the auto-discovered EC2 IAM instance profile (or an IAM account configured on the HF via `aws_account_ext.conf` / Splunk UI if using cross-account `aws_iam_role`). Never put `aws_secret_access_key` in Git.

### Alternative: Generic S3 Polling (`[aws_s3://...]`)

Only use Generic S3 when you **cannot** configure S3→SQS event notifications (e.g., a legacy bucket you don't own):

```ini
[aws_s3://legacy_s3_logs]
aws_account = EC2_Instance_Profile
bucket_name = my-legacy-logs-bucket
key_name = logs/
initial_scan_datetime = 2026-01-01T00:00:00Z
polling_interval = 300
index = aws_s3
sourcetype = aws:s3:custom
disabled = 0
```

> **Caution:** Generic S3 polling uses a local checkpoint file on the Heavy Forwarder. Only ever assign a `[aws_s3://...]` input to **one** Heavy Forwarder, or you will ingest duplicate events.

---

## Step 4 — Target Only the Heavy Forwarder in `serverclass.conf`

Edit `deployment-server/serverclass.conf` so `Splunk_TA_aws` and `org_aws_inputs` go **only** to Heavy Forwarders (never to Universal Forwarders):

```ini
[serverClass:heavy_forwarders]
whitelist.0 = hf*.lab.internal
machineTypesFilter = linux-x86_64

[serverClass:heavy_forwarders:app:Splunk_TA_aws]
[serverClass:heavy_forwarders:app:org_aws_inputs]
```

*(Ensure the Heavy Forwarder also matches `[serverClass:all_forwarders]` so it receives `org_all_forwarder_outputs` and forwards data to the indexer cluster on port `9997`.)*

---

## Step 5 — Validate, Commit, and Deploy

On your MacBook:

```bash
./lab validate
```

Commit, open an MR, merge to `main`, build the release bundle (`./lab bundle`), transfer to S3, and deploy on the RHEL management server:

```bash
cd /opt/splunk-lab/current
ansible-playbook playbooks/deliver-apps.yml --check --diff --ask-vault-pass
ansible-playbook playbooks/deliver-apps.yml --ask-vault-pass
```

`deliver-apps.yml` automatically updates:
1. Cluster Manager → pushes `aws_cloudtrail` and `aws_s3` indexes to indexers.
2. SHC Deployer → pushes `Splunk_TA_aws` search-time knowledge objects to search heads.
3. Deployment Server → pushes `Splunk_TA_aws` + `org_aws_inputs` to `hf*.lab.internal`.

---

## Step 6 — Verify in the Lab

### 1. Confirm Apps Landed Only on the Heavy Forwarder
On the Deployment Server (`ds01`):

```bash
/opt/splunk/bin/splunk list deploy-clients
```

Confirm `hf01` lists `Splunk_TA_aws` and `org_aws_inputs`, and no Universal Forwarders list them.

### 2. Check Effective Config on the Heavy Forwarder
On `hf01`:

```bash
/opt/splunk/bin/splunk btool inputs list aws_sqs_based_s3 --debug
```

### 3. Check TA Internal Logs for Errors
On a Search Head:

```spl
index=_internal host=hf* source="*splunk_ta_aws*" (ERROR OR WARN)
| stats count by log_level, message
```

### 4. Confirm Events Are Indexing
```spl
index=aws_cloudtrail sourcetype=aws:cloudtrail
| stats count by eventSource, eventName
| sort - count
```

```spl
index=aws_s3
| stats count by source, sourcetype
```

---

## Common Pitfalls

- **VPC Endpoint / Security Group timeouts:** If `splunk_ta_aws` logs `ConnectTimeoutError` or `EndpointConnectionError`, verify the HF's security group allows outbound TCP `443` to the SQS/S3/STS VPC Endpoints and DNS resolution returns private VPC endpoint IPs.
- **KMS `AccessDenied`:** Encrypted CloudTrail/S3 buckets require `kms:Decrypt` on both the HF's IAM role **and** the KMS key policy.
- **SQS message backlog / reprocessing:** If SQS `VisibilityTimeout` is shorter than the time it takes the HF to download and parse a large S3 file, the message reappears and gets ingested twice. Set `VisibilityTimeout >= 300` seconds.
- **Deploying `Splunk_TA_aws` to UFs by mistake:** Always scope `Splunk_TA_aws` to a dedicated `heavy_forwarders` server class, never `all_forwarders` or `linux_hosts`.
