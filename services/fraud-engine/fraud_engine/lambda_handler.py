import os
from functools import lru_cache

import boto3

from .processor import Processor, handle_batch
from .storage import Storage


@lru_cache(maxsize=1)
def processor() -> Processor:
    return Processor(Storage(boto3.client("dynamodb"), os.environ["TABLE_NAME"]))


def handler(event, context):
    return handle_batch(event["Records"], processor())
