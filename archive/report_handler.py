import os
import boto3

RECIPIENT = os.environ["RECIPIENT_EMAIL"]
SENDER = os.environ["SENDER_EMAIL"]
BUCKET_NAME = os.environ["BUCKET_NAME"]
s3 = boto3.client("s3")
ses = boto3.client("ses")

def lambda_handler(event, context):
    counts = {}
    sizes = {}

    paginator = s3.get_paginator("list_objects_v2")
    for page in paginator.paginate(Bucket=BUCKET_NAME):
        for obj in page.get("Contents", []):
            storage_class = obj["StorageClass"]
            counts[storage_class] = counts.get(storage_class, 0) + 1
            sizes[storage_class] = sizes.get(storage_class, 0) + obj["Size"]

    rates = {"STANDARD": 0.023, "DEEP_ARCHIVE": 0.00099}

    total_objects = sum(counts.values())
    total_bytes = sum(sizes.values())

    lines = [f"Archive bucket: {BUCKET_NAME}",
             f"Total objects: {total_objects}",
             f"Total size (bytes): {total_bytes}",
             f"Total size: {total_bytes / (1024 ** 3):.2f} GB",
             ""]
    total_cost = 0.0
    for storage_class in counts:
        gb = sizes[storage_class] / (1024 ** 3)
        cost = gb * rates.get(storage_class, 0)
        total_cost += cost
        lines.append(f"{storage_class}: {counts[storage_class]} objects, {gb:.2f} GB, ${cost:.2f}")
    lines.append("")
    lines.append(f"Total estimated monthly cost: ${total_cost:.2f}")        
    report = "\n".join(lines)

    ses.send_email(
        Source=SENDER,
        Destination={"ToAddresses": [RECIPIENT]},
        Message={
            "Subject": {"Data": f"Archive Report - {BUCKET_NAME}"},
            "Body": {"Text": {"Data": report}},
        },
    )

    return {"objects": total_objects, "bytes": total_bytes, "cost": total_cost}
                                                                        