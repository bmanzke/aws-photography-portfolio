# Stem and Stars — Serverless Photography Portfolio with an Automated Image Pipeline

**Live:** https://stemandstars.com

## What this is
My photography portfolio, built as a real serverless system on AWS. The site updates itself: I upload a full-quality photo to a storage bucket, and within seconds a resized web image, a thumbnail, and a catalog entry appear — the gallery page rebuilds its own index and displays the new photo. No manual website edits per photo.

## Architecture
```mermaid
flowchart LR
    Me([Me, the photographer]) -->|upload original photo| Originals[(S3 originals bucket — private)]
    Originals -->|upload event triggers| Lambda[Lambda PhotoPipeline — resize, EXIF, catalog]
    Lambda -->|1600px image + 400px thumbnail| Site[(S3 website bucket — private)]
    Lambda -->|write catalog record| Catalog[(DynamoDB PhotoCatalog)]
    Catalog -->|rebuild photos.json| Site
    Site -->|served via Origin Access Control| CF[CloudFront — HTTPS]
    Visitor([Visitor]) -->|stemandstars.com| CF
    Push([Me, code changes]) -->|git push| Actions[GitHub Actions]
    Actions -->|OIDC — no stored AWS keys| Site
```
- **Amazon S3 (two buckets)** — a private "originals" bucket for full-quality uploads, and a private website bucket holding the page, resized images, thumbnails, and a generated `photos.json` index.
- **Amazon CloudFront** — serves the site over HTTPS from the private website bucket using Origin Access Control (the bucket is never public). Custom domain via **Route 53**, certificate from **AWS Certificate Manager** (apex + wildcard).
- **AWS Lambda (Python 3.12, Pillow layer)** — triggered by every upload to the originals bucket. Applies EXIF orientation, extracts camera model and date taken, generates a 1600px web image and a 400px thumbnail, writes a catalog record, then rebuilds `photos.json` from the catalog.
- **Amazon DynamoDB (on-demand)** — `PhotoCatalog` table, partition key `photoId` (the file name, so re-uploading a photo updates its record instead of duplicating it).
- **IAM** — the function runs on a least-privilege execution role: read originals, write web assets, and work with only its own table.

## Repo layout
- `/site` — the web page (`index.html`). The gallery is data-driven: it fetches `photos.json` and builds itself.
- `/lambda` — the `PhotoPipeline` function code.
- `/archive` — the `ArchiveReport` function code (Project 2's monthly storage report).
- `/terraform` — the Phase 3 rebuild of this same stack as infrastructure as code.

## Design decisions worth noting
- **The catalog is the single source of truth.** The page renders whatever `photos.json` says; the manifest is rebuilt from DynamoDB after every processed upload.
- **Titles come from file names** (hyphens/underscores become spaces), so naming a file well before upload is the whole content workflow.
- **Delete handling is deliberately simple:** removing a photo means deleting its catalog item; the next upload rebuilds the index. A delete-event trigger is a known future improvement.
- **Cost:** roughly $1.43/month — breakdown below.

## Monthly cost
| Item | Cost |
|---|---|
| Domain — stemandstars.com (Route 53) | ~$16/year (≈ $1.33/month) |
| S3 — storage and requests for both buckets | under $0.10/month |
| CloudFront — delivery | pennies; this traffic sits inside the free tier |
| Lambda + DynamoDB | $0.00 at this scale (free tier) |
| **Total** | **≈ $1.43/month** |

## What broke, and what I learned (Oct 31, 2026 debugging session)
- **The function failed at startup with `KeyError: 'TABLE_NAME'`** — I had typed the environment variable as `Table_NAME`. AWS names are case-sensitive everywhere; the fix was one character.
- **DynamoDB then rejected every write:** the table's partition key had been created as `photoID` while the code writes `photoId`. A key schema can't be edited after creation, so the table was recreated — painless while it was still empty.
- **Method that worked:** read the CloudWatch logs first, fix the exact named cause, re-upload to re-trigger (S3 does not replay past upload events).

## What broke, and what I learned (Nov 1 2026 - CI/CD incidents)
- **GitHub Actions couldn't assume the deploy role.** The OIDC trust policy expected GitHub's old subject format, but CloudTrail showed the actual `sub` claim had changed to embed numeric IDs (`repo:bmanzke@214350599/aws-photography-portfolio@1440835875:*`). Lesson: when auth fails, read the real claim from the audit log instead of guessing at the policy — then pin the trust condition to what the token actually says.
- **My first successful deploy deleted every generated image and thumbnail.** The workflow used `aws s3 sync --delete`, which mirrors the source folder exactly — and the Lambda-generated files aren't in the local folder, so sync treated them as deletions. Originals were never at risk (separate bucket, by design). I recovered by re-copying the originals to re-trigger the pipeline and invalidating CloudFront, then hardened the workflow to deploy only `index.html` via `s3 cp`. Lesson: a deploy step should never carry a delete flag near assets another system generates.
## Project 2 — Glacier RAW archive with a self-reporting Lambda (Dec 6, 2026)

The portfolio site holds web copies. This project protects the irreplaceable files behind it: the full working archive — RAW files, Affinity masters, and finals (308 objects, 11.43 GB) — synced to a dedicated S3 bucket that ages everything into Glacier Deep Archive, with a scheduled Lambda that emails me a monthly storage and cost report.

- **Amazon S3** — bucket `brettmanzke-photo-archive-tf` (Terraform): versioning on, AES256 encryption, public access fully blocked. Lifecycle rule transitions objects to **Glacier Deep Archive** (~$0.00099/GB-month) 30 days after upload, and aborts incomplete multipart uploads after 7 days.
- **Sync workflow** — `aws s3 sync` from the local archive folder mirrors the folder tree into the bucket; syncs after the first add `--exclude ".DS_Store"`.
- **AWS Lambda (Python 3.12)** — `ArchiveReport-tf` lists the bucket with the `list_objects_v2` paginator, tallies object counts and bytes by storage class, estimates monthly cost per class, and emails the report via **SES**. Least-privilege role: `s3:ListBucket` on this bucket only, plus SES send on the two identities it needs.
- **Amazon EventBridge** — a monthly schedule (`cron(0 14 1 * ? *)`) invokes the report on the 1st. Verified by manual invoke Dec 6, 2026: 308 objects, 11.43 GB, $0.26/month while still in Standard — about a penny a month once the archive reaches Deep Archive.

## What broke, and what I learned (Dec 6, 2026 — archive build)
- **Two overlapping syncs duplicated the archive.** A partial first sync put files loose at the bucket root; the full second sync built the correct folder tree alongside them (504 objects instead of 308). I dumped the recursive listing, confirmed exactly which keys were duplicates, audited a `sync --delete` dry run line by line (196 deletes, all duplicates, zero under the real prefixes), then ran it for real. Versioning meant even the "deleted" copies survive as prior versions. Lesson: `--delete` is safe only after the dry run has been read, not skimmed.
- **Terraform names can't contain dots.** I labeled a data source `archive_report.zip` from memory; Terraform rejected it — labels allow only letters, digits, underscores, and dashes (`archive_report_zip`). The file name the label points at is a separate thing.
- **In Terraform, quotes mean literal text.** `BUCKET_NAME = "aws_s3_bucket.archive.bucket"` hands the function that exact string; without quotes it's a reference that resolves to the real bucket. The same slip in an IAM policy `Resource` silently grants access to a bucket that doesn't exist.
- **A transposed-letter typo survived three code reviews.** The handler defined `RECEIPIENT` and used `RECIPIENT`; Python's `NameError` named it exactly, and the stack trace showed the function had done all its real work (listing, tallying, report) before failing on the email's address line. Lesson: read the error literally — it usually names the cause.

## Status
- **Phase 1** (site, domain, HTTPS) — complete Oct 24, 2026.
- **Phase 2** (automated pipeline + catalog) — complete Oct 31, 2026.
- **Phase 3** (Terraform rebuild + GitHub Actions CI/CD with OIDC) — complete Nov 1, 2026. The live site runs entirely on the Terraform-managed stack.
- **Design phase** — complete Nov 6, 2026: hand-written HTML/CSS/JavaScript front end (rotating hero, data-driven gallery with title/date captions, lightbox), still rendered from the same `photos.json` contract. Photos live.
- **Project 1.5** (AWS-native contact form) — complete Nov 7, 2026: HTTP API + Lambda + SES, DKIM-signed sending from the site's own domain.
- **Project 2** (Glacier RAW archive + monthly report Lambda) — complete Dec 6, 2026. Restore test scheduled for early Jan 2027, after the first objects reach Deep Archive.
- **Next:** Rekognition-powered photo tagging for the gallery.