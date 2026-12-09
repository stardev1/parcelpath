#!/usr/bin/env python3

"""
ParcelPath Smoke Test
Checks the live website and main API endpoints.
Uses Python standard library only.
"""

import json
import os
import sys
from urllib.request import urlopen
from urllib.parse import urlencode

# Live ParcelPath server address
BASE_URL = os.environ.get(
    "PARCELPATH_URL",
    "http://52.203.129.176"
)

# Track failed tests
failures = 0


def run_test(name, url, check):
    """Run one HTTP test and report PASS or FAIL."""
    global failures

    try:
        with urlopen(url, timeout=10) as response:
            status = response.status
            body = response.read().decode("utf-8")

        if check(status, body):
            print(f"PASS: {name}")
        else:
            print(f"FAIL: {name} - Unexpected response")
            failures += 1

    except Exception as error:
        print(f"FAIL: {name} - {error}")
        failures += 1


# Test 1: Homepage
run_test(
    "Homepage loads",
    BASE_URL + "/",
    lambda status, body: status == 200 and len(body) > 0
)


# Test 2: API health
def check_health(status, body):
    data = json.loads(body)
    return status == 200 and data.get("status") == "ok"


run_test(
    "API health",
    BASE_URL + "/api/health",
    check_health
)


# Test 3: Five hubs
def check_hubs(status, body):
    data = json.loads(body)
    hubs = data.get("hubs", [])

    expected_codes = {"CHI", "DET", "ATL", "DAL", "SEA"}
    actual_codes = {hub.get("code") for hub in hubs}

    return (
        status == 200
        and len(hubs) == 5
        and actual_codes == expected_codes
    )


run_test(
    "Five hubs returned",
    BASE_URL + "/api/hubs",
    check_hubs
)


# Test 4: Price quote
quote_parameters = urlencode({
    "from": "CHI",
    "to": "ATL",
    "weightKg": "2.5",
    "service": "express"
})

quote_url = BASE_URL + "/api/quote?" + quote_parameters


def check_quote(status, body):
    data = json.loads(body)
    quote = data.get("quote")

    return (
        status == 200
        and isinstance(quote, dict)
        and bool(quote)
    )


run_test(
    "Price quote CHI to ATL",
    quote_url,
    check_quote
)


# Final result
print("\n========== SMOKE TEST SUMMARY ==========")

if failures == 0:
    print("All smoke tests passed!")
    sys.exit(0)
else:
    print(f"{failures} test(s) failed.")
    sys.exit(1)

