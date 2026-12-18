import json
import time
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


REVIEW_INPUT = {
    "customerId": "cus-demo-001", "amountMinor": 600_000, "currency": "USD",
    "country": "US", "merchantId": "mrc-grocery", "deviceId": "dev-new-001",
}
APPROVE = {"action": "APPROVE", "reasonCode": "SYNTHETIC_ACTIVITY_CONFIRMED"}


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = build_opener(NoRedirect())


def call(base: str, path: str, payload=None, headers=None):
    if not path.startswith("/") or path.startswith("//") or urlsplit(path).netloc:
        raise ValueError("expected a relative API path")
    request = Request(base.rstrip("/") + path, headers=headers or {})
    if payload is not None:
        request.data = json.dumps(payload).encode()
        request.add_header("Content-Type", "application/json")
    try:
        response = OPENER.open(request, timeout=5)
    except HTTPError as error:
        response = error
    with response:
        return response.code, dict(response.headers.items()), json.load(response)


def poll(test, description: str, timeout=30):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = test()
        if result:
            return result
        time.sleep(0.3)
    raise AssertionError(f"Timed out waiting for {description}")
