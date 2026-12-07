"""GitHub API client for discovering releases and assets."""

from __future__ import annotations

import base64
import hashlib
import logging
import re
import time
import tomllib
from dataclasses import dataclass, field

import httpx

logger = logging.getLogger(__name__)

# Matches wheel and sdist filenames (not the auto-generated source archives)
_WHEEL_RE = re.compile(r"\.whl$")
_SDIST_RE = re.compile(r"\.tar\.gz$")

# Tag patterns to extract version
_TAG_VERSION_RE = re.compile(
    r"^v?\.?(\d+(?:\.\d+)*(?:[-._]?(?:a|b|rc|dev|post)\d*)?)$"
)

# Hash downloads are retried on transient failures (5xx, 429, transport errors).
_HASH_ATTEMPTS = 3
_HASH_RETRY_BASE_DELAY = 1.0  # seconds; doubled after each failed attempt


@dataclass
class Asset:
    """A downloadable file attached to a release."""

    filename: str
    url: str
    sha256: str = ""
    is_wheel: bool = False
    is_sdist: bool = False


@dataclass
class Release:
    """A single release of a package."""

    tag: str
    version: str
    assets: list[Asset] = field(default_factory=list)


@dataclass
class PackageReleases:
    """All releases for a single repo/package."""

    org: str
    repo: str
    package_name: str  # normalised name from the wheel or derived from repo
    releases: list[Release] = field(default_factory=list)
    import_names: list[str] = field(default_factory=list)
    # "tag/filename" of assets indexed without a sha256 because the download failed
    hash_failures: list[str] = field(default_factory=list)


def parse_version_from_tag(tag: str) -> str | None:
    """Extract a PEP 440-ish version string from a git tag.

    Handles: v1.2.3, 1.2.3, v.1.2.3, v3.6
    Returns None if the tag doesn't look like a version.
    """
    m = _TAG_VERSION_RE.match(tag)
    if m:
        return m.group(1)
    return None


def _package_name_from_wheel(filename: str) -> str | None:
    """Extract the normalised package name from a wheel filename.

    Wheel filenames follow: {name}-{version}(-{build})?-{python}-{abi}-{platform}.whl
    """
    parts = filename.split("-")
    if len(parts) >= 3:
        return _normalise_name(parts[0])
    return None


def _normalise_name(name: str) -> str:
    """PEP 503 normalise a package name: lowercase, replace runs of [-_.] with -."""
    return re.sub(r"[-_.]+", "-", name).lower()


def _package_name_from_repo(repo: str) -> str:
    """Derive a normalised package name from a repo name."""
    return _normalise_name(repo)


def _is_auto_generated_archive(filename: str) -> bool:
    """Check if a filename looks like GitHub's auto-generated source archive.

    GitHub auto-generates archives named like the tag or repo, not like
    a Python sdist (which is named {package}-{version}.tar.gz).
    """
    # Auto-generated archives don't have a version pattern like pkg-1.0.0.tar.gz
    # They're typically just the tag name or repo name
    # A real sdist has: {name}-{version}.tar.gz where version is numeric
    if not filename.endswith(".tar.gz"):
        return False
    stem = filename.removesuffix(".tar.gz")
    # Real sdists contain a version-like suffix after a dash: name-1.2.3
    if re.search(r"-\d+(\.\d+)+$", stem):
        return False
    return True


def _compute_sha256(client: httpx.Client, url: str) -> str:
    """Stream-download a URL and compute its SHA-256 hash."""
    h = hashlib.sha256()
    with client.stream("GET", url, follow_redirects=True) as resp:
        resp.raise_for_status()
        for chunk in resp.iter_bytes(chunk_size=8192):
            h.update(chunk)
    return h.hexdigest()


def _is_retryable(exc: httpx.HTTPError) -> bool:
    """Return True for transient failures: transport errors, 5xx and 429 responses."""
    if isinstance(exc, httpx.HTTPStatusError):
        status = exc.response.status_code
        return status >= 500 or status == 429
    return isinstance(exc, httpx.TransportError)


def _compute_sha256_with_retry(client: httpx.Client, url: str) -> str:
    """Compute a SHA-256 hash, retrying transient failures with exponential backoff.

    Non-transient errors (such as a 404) are raised immediately. After the final
    attempt the last httpx.HTTPError is re-raised.
    """
    delay = _HASH_RETRY_BASE_DELAY
    for attempt in range(1, _HASH_ATTEMPTS + 1):
        try:
            return _compute_sha256(client, url)
        except httpx.HTTPError as exc:
            if attempt == _HASH_ATTEMPTS or not _is_retryable(exc):
                raise
            logger.warning(
                "sha256 attempt %d/%d failed for %s (%s); retrying in %.0fs",
                attempt,
                _HASH_ATTEMPTS,
                url,
                exc,
                delay,
            )
            time.sleep(delay)
            delay *= 2
    raise AssertionError("unreachable")  # pragma: no cover


def _hash_asset(
    client: httpx.Client,
    url: str,
    label: str,
    failures: list[str],
    *,
    compute_hashes: bool,
) -> str:
    """Return the SHA-256 for an asset, or "" if hashing is disabled or fails.

    A failed hash must not remove the asset from the index: the file is still
    installable without the #sha256 fragment. The failure is logged and appended
    to failures so the caller can report it.
    """
    if not compute_hashes:
        return ""
    try:
        return _compute_sha256_with_retry(client, url)
    except httpx.HTTPError:
        logger.error(
            "%s: could not compute sha256, indexing without hash", label, exc_info=True
        )
        failures.append(label)
        return ""


def check_repo_public(org: str, repo: str, client: httpx.Client) -> None:
    """Raise ValueError if the repo is private or archived.

    Repos listed by hand in config.toml are not filtered by discover_repos's
    "type: public" / non-archived checks, so a private or archived repo could
    otherwise be indexed. This matters once the publisher uses a token that can
    read private repos: a private repo added to config.toml by mistake would
    have its name, versions, filenames and hashes published even though the
    files themselves would still 404 for others.
    """
    resp = client.get(f"https://api.github.com/repos/{org}/{repo}")
    resp.raise_for_status()
    data = resp.json()

    if data.get("private"):
        raise ValueError(f"{org}/{repo} is private; refusing to index it")
    if data.get("archived"):
        raise ValueError(f"{org}/{repo} is archived; refusing to index it")


def get_import_names(org: str, repo: str, client: httpx.Client) -> list[str]:
    """Fetch the top-level importable package names for a repo.

    Reads pyproject.toml from the repo's default branch via the GitHub Contents
    API. Tries tool.hatch.build.targets.wheel.packages first; falls back to
    listing the src/ directory. Returns an empty list on any failure.
    """
    contents_url = f"https://api.github.com/repos/{org}/{repo}/contents"

    try:
        resp = client.get(f"{contents_url}/pyproject.toml")
        if resp.status_code == 404:
            logger.debug("%s/%s: no pyproject.toml found", org, repo)
            return []
        resp.raise_for_status()

        raw_toml = base64.b64decode(resp.json()["content"])
        pyproject = tomllib.loads(raw_toml.decode())

        # Try explicit hatchling wheel packages list first
        packages_list: list[str] = (
            pyproject.get("tool", {})
            .get("hatch", {})
            .get("build", {})
            .get("targets", {})
            .get("wheel", {})
            .get("packages", [])
        )
        if packages_list:
            # Entries look like "src/foo" or "foo" — strip leading src/ if present
            names = [p.removeprefix("src/").strip("/") for p in packages_list]
            logger.debug("%s/%s: import names from pyproject.toml: %s", org, repo, names)
            return names

        # Fall back to listing src/ directory
        resp2 = client.get(f"{contents_url}/src")
        if resp2.status_code == 404:
            logger.debug("%s/%s: no src/ directory found", org, repo)
            return []
        resp2.raise_for_status()

        names = [
            entry["name"]
            for entry in resp2.json()
            if entry["type"] == "dir" and not entry["name"].startswith(".")
        ]
        logger.debug("%s/%s: import names from src/ listing: %s", org, repo, names)
        return sorted(names)

    except Exception:
        logger.warning("%s/%s: could not determine import names", org, repo, exc_info=True)
        return []


def get_releases(
    org: str,
    repo: str,
    client: httpx.Client,
    *,
    compute_hashes: bool = True,
) -> PackageReleases:
    """Fetch all releases for a repo and categorise their assets.

    For releases with wheel/sdist assets, records their download URLs.
    For releases without built assets, uses the auto-generated source tarball
    as a fallback.

    If an asset's SHA-256 cannot be computed after retries, the asset is still
    indexed without a hash and recorded in PackageReleases.hash_failures.
    """
    url = f"https://api.github.com/repos/{org}/{repo}/releases"
    releases: list[Release] = []
    hash_failures: list[str] = []
    package_name: str | None = None

    page = 1
    while True:
        resp = client.get(url, params={"per_page": 100, "page": page})
        resp.raise_for_status()
        data = resp.json()

        if not data:
            break

        for rel in data:
            tag = rel["tag_name"]
            version = parse_version_from_tag(tag)
            if version is None:
                logger.warning(
                    "%s/%s: skipping tag %r (can't parse version)", org, repo, tag
                )
                continue

            assets: list[Asset] = []
            has_built_asset = False

            # Check release assets for wheels and sdists
            for asset in rel.get("assets", []):
                name = asset["name"]
                download_url = asset["browser_download_url"]

                if _WHEEL_RE.search(name):
                    sha = _hash_asset(
                        client,
                        download_url,
                        f"{tag}/{name}",
                        hash_failures,
                        compute_hashes=compute_hashes,
                    )
                    assets.append(
                        Asset(
                            filename=name,
                            url=download_url,
                            sha256=sha,
                            is_wheel=True,
                        )
                    )
                    has_built_asset = True
                    # Try to detect package name from wheel
                    if package_name is None:
                        package_name = _package_name_from_wheel(name)

                elif _SDIST_RE.search(name) and not _is_auto_generated_archive(name):
                    sha = _hash_asset(
                        client,
                        download_url,
                        f"{tag}/{name}",
                        hash_failures,
                        compute_hashes=compute_hashes,
                    )
                    assets.append(
                        Asset(
                            filename=name,
                            url=download_url,
                            sha256=sha,
                            is_sdist=True,
                        )
                    )
                    has_built_asset = True

            # Fallback: use the auto-generated source tarball
            if not has_built_asset:
                tarball_url = rel.get("tarball_url", "")
                if tarball_url:
                    # Construct a proper filename for the source archive
                    fallback_name = f"{repo}-{version}.tar.gz"
                    sha = _hash_asset(
                        client,
                        tarball_url,
                        f"{tag}/{fallback_name}",
                        hash_failures,
                        compute_hashes=compute_hashes,
                    )
                    assets.append(
                        Asset(
                            filename=fallback_name,
                            url=tarball_url,
                            sha256=sha,
                            is_sdist=True,
                        )
                    )
                    logger.info(
                        "%s/%s %s: no built assets, using source tarball",
                        org,
                        repo,
                        tag,
                    )

            if assets:
                releases.append(Release(tag=tag, version=version, assets=assets))

        page += 1

    if package_name is None:
        package_name = _package_name_from_repo(repo)

    return PackageReleases(
        org=org,
        repo=repo,
        package_name=package_name,
        releases=releases,
        hash_failures=hash_failures,
    )


def discover_repos(
    org: str,
    client: httpx.Client,
    *,
    prefix: str,
) -> list[str]:
    """Discover non-archived repos in an org whose names start with prefix."""
    repos: list[str] = []
    url = f"https://api.github.com/orgs/{org}/repos"
    page = 1

    while True:
        resp = client.get(url, params={"per_page": 100, "page": page, "type": "public"})
        resp.raise_for_status()
        data = resp.json()

        if not data:
            break

        for repo in data:
            if repo["archived"]:
                continue
            if repo["name"].startswith(prefix):
                repos.append(repo["name"])

        page += 1

    return sorted(repos)


def make_client(token: str | None = None) -> httpx.Client:
    """Create an httpx client with optional GitHub token auth."""
    headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"

    return httpx.Client(
        headers=headers,
        timeout=httpx.Timeout(30.0, connect=10.0),
        follow_redirects=True,
    )
