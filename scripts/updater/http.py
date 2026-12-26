# Copyright (c) 2026 Bad3r

"""HTTP utilities for fetching data from URLs."""

import json
import os
import urllib.parse
import urllib.request
from typing import cast

type JsonValue = bool | int | float | str | list[JsonValue] | dict[str, JsonValue] | None
type JsonObject = dict[str, JsonValue]
type JsonArray = list[JsonValue]


def _request(url: str) -> urllib.request.Request:
    """Authenticate only the initial request to the GitHub HTTPS API origin."""
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme not in {"http", "https"}:
        msg = f"Refusing to fetch non-HTTP(S) URL: {url}"
        raise ValueError(msg)
    req = urllib.request.Request(url)  # noqa: S310
    if (
        parsed.scheme == "https"
        and parsed.netloc.lower() in {"api.github.com", "api.github.com:443"}
        and (token := os.environ.get("GITHUB_TOKEN"))
    ):
        req.add_unredirected_header("Authorization", f"token {token}")
    return req


# Default user-agent avoids 403s from servers that block Python's default.
DEFAULT_USER_AGENT = "llm-agents-updater"


def fetch_text(url: str, *, timeout: int = 30, user_agent: str = DEFAULT_USER_AGENT) -> str:
    """Fetch text content from a URL.

    Args:
        url: URL to fetch
        timeout: Request timeout in seconds
        user_agent: User-Agent header value

    Returns:
        Response body as text

    Raises:
        urllib.error.URLError: If the request fails

    """
    req = _request(url)
    req.add_header("User-Agent", user_agent)
    with urllib.request.urlopen(req, timeout=timeout) as response:  # noqa: S310
        data: bytes = response.read()
        return data.decode("utf-8")


def fetch_json(url: str, *, timeout: int = 30) -> JsonObject | JsonArray:
    """Fetch and parse JSON from a URL.

    Args:
        url: URL to fetch
        timeout: Request timeout in seconds

    Returns:
        Parsed JSON data (dict or list)

    Raises:
        urllib.error.URLError: If the request fails
        json.JSONDecodeError: If response is not valid JSON

    """
    text = fetch_text(url, timeout=timeout)
    return cast("JsonObject | JsonArray", json.loads(text))
