# Splunk Lab — How-To Guides

Quick, task-focused guides for updating individual components of the `splunk-lab` stack. For architecture, governance, and variable placement rules, see [ENGINEERING_GUIDE.md](../ENGINEERING_GUIDE.md).

## Guides

| Guide | Component / Tier | Delivery Mechanism |
|---|---|---|
| [Add a new index to the indexer cluster](add-indexer-cluster-index.md) | Indexers (`apps/manager-apps/`) | Cluster Manager (`apply cluster-bundle`) |
| [Add index-time parsing, filtering, or masking](add-index-time-parsing-and-routing.md) | Indexers or Heavy Forwarders (`props.conf` / `transforms.conf`) | Cluster Manager or Deployment Server |
| [Add a forwarder input and server class](add-forwarder-input-and-serverclass.md) | Universal Forwarders (`apps/deployment-apps/` + `serverclass.conf`) | Deployment Server (`reload deploy-server`) |
| [Update the Windows TA for a subset of servers (new Event Log channel)](update-windows-ta-scoped-events.md) | Forwarders + Indexers + Search Heads (multi-tier TA overlay pattern) | Deployment Server, Cluster Manager, SHC Deployer |
| [Ingest AWS CloudTrail and S3 logs (`Splunk_TA_aws`)](ingest-aws-cloudtrail-and-s3.md) | Heavy Forwarder + Indexers + Search Heads (SQS-Based S3 + IAM Role + VPC Endpoints) | Deployment Server, Cluster Manager, SHC Deployer |
| [Update or deploy a Search Head Cluster app](update-search-head-cluster-app.md) | Search Heads (`apps/shcluster-apps/`) | SHC Deployer (`apply shcluster-bundle`) |
| [Upgrade a vendor TA or Splunk version](upgrade-splunk-or-ta-version.md) | Multi-tier TAs (`apps/`) or Splunk binaries (`versions.yml`) | `deliver-apps.yml` or `site.yml` |

---

## Standard Change Loop

Every how-to follows the same Git-to-lab pipeline:

```bash
# 1. Branch from main (MacBook)
git switch main && git pull
git switch -c <your-name>/<short-topic>

# 2. Edit files in apps/ and/or deployment-server/serverclass.conf

# 3. Validate locally (checks .conf syntax, app.conf, index refs, serverclass refs, YAML)
./lab validate

# 4. Commit and open a Merge Request
git add -A
git commit -m "<concise summary of what changes in the lab>"
git push -u origin <your-name>/<short-topic>
glab mr create --fill
```

After the MR is merged to `main`:

1. **Release owner (MacBook):** `./lab vendor && ./lab bundle` -> hand off `dist/<release>.tar.gz` and `.sha256` for S3 import (`releases/`).
2. **Operator (RHEL management server):**
   ```bash
   aws s3 cp s3://<bucket>/releases/<release>.tar.gz .
   aws s3 cp s3://<bucket>/releases/<release>.tar.gz.sha256 .
   sudo bash install-release.sh <release>.tar.gz
   cd /opt/splunk-lab/current
   ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/deliver-apps.yml --check --diff --ask-vault-pass
   ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/deliver-apps.yml --ask-vault-pass
   ```

> **Reminder:** Never edit files directly on the management server or Splunk nodes. `playbooks/deliver-apps.yml` syncs `manager-apps/`, `shcluster-apps/`, and `deployment-apps/` with `delete: true`, so any untracked server-side edits will be overwritten on the next deploy.
