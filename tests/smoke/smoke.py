#!/usr/bin/env python3
"""Smoke tests for a running ONLYOFFICE Workspace installation.

One script for every platform: DEB/RPM packages (WS_SERVICES=systemd), the Docker
installation (docker) and the Windows installers (windows). The checks go through
the public HTTP API of the portal; only the service check and the editor check (it
waits for the fonts of Docs) run commands on the Workspace host, through WS_EXEC.

Order of checks:
  1. portal: answers, the first-run wizard, login, versions, services of the host
  2. modules: people, documents (upload and download), projects, CRM, mail,
     calendar with its CalDAV server (Radicale)
  3. integrations: Docs (conversion through the portal, the editor in a headless
     Chrome: type, close, the saved version must contain the text), Talk (XMPP),
     Control Panel
Checks of components the edition does not ship (WS_EDITION) are reported as SKIP.
Every object a check creates is removed at its end, the portal owner stays.

The wizard: a fresh portal redirects to Wizard.aspx; the script completes it with
WS_ADMIN_EMAIL and WS_ADMIN_PASSWORD, the same way the page does. A portal that
has passed the wizard needs the password of that account. An Enterprise package
install without a license file asks for one in the wizard: without WS_LICENSE or
WS_LICENSE_FILE the checks that need a login are skipped.

Requirements on the runner: python3; selenium (pip) and Google Chrome or a remote
WebDriver for the editor check; for WS_SERVICES=docker the docker CLI.

Env:
  WS_URL              portal URL from the runner                 (default http://localhost)
  WS_EDITION          WORKSPACE_ENTERPRISE, WORKSPACE or GROUPS  (default WORKSPACE_ENTERPRISE)
                      GROUPS has no Docs and no Talk
  WS_SERVICES         systemd, docker, windows or none           (default systemd)
  WS_EXEC             command prefix that runs a script as root/administrator on the
                      Workspace host; the script is appended as one argument
                      (default: sudo sh -c for systemd, sh -c for docker,
                      powershell -NoProfile -Command for windows)
  WS_ADMIN_EMAIL      owner e-mail                               (default admin@example.com)
  WS_ADMIN_PASSWORD   owner password; set it when the wizard is already passed
                      (default: a random one, printed; masked in GitHub Actions)
  WS_WIZARD_PASSED    true = the wizard must already be passed, as after an update: a portal
                      that shows it again has lost its data
  WS_LICENSE          text of the license the wizard uploads when it asks for one (a CI secret)
  WS_LICENSE_FILE     file with that license, used when WS_LICENSE is empty
  WS_MAIL_SERVER      true = a Mail Server must be connected (Docker with the mail container)
  WS_XMPP             host:port of the Talk server to check over plain XMPP too; Talk is
                      always checked over BOSH through the portal (default: empty)
  EXPECTED_VERSION    version of Community Server the portal must report (empty = any)
  WS_START_TIMEOUT    seconds to wait for the portal to answer   (default 900)
  SELENIUM_REMOTE_URL remote WebDriver instead of a local Chrome
  SMOKE_ONLY          regex, run only the checks whose name matches (and the checks they depend on)
  SMOKE_SKIP          regex, skip the checks whose name matches (unless another check needs them)
  SMOKE_ARTIFACTS     directory for browser screenshots (empty = no screenshots)
  SMOKE_TITLE         title of the GitHub step summary table
"""
import base64
import gzip
import hashlib
import http.cookiejar
import io
import json
import os
import re
import secrets
import shlex
import socket
import subprocess
import sys
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request
import uuid
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo

WS_URL = os.environ.get("WS_URL", "http://localhost").rstrip("/")
EDITION = os.environ.get("WS_EDITION", "WORKSPACE_ENTERPRISE").upper()
SERVICES = os.environ.get("WS_SERVICES", "systemd")
DEFAULT_EXEC = {
    "systemd": ["sudo", "sh", "-c"],
    "docker": ["sh", "-c"],
    "windows": ["powershell", "-NoProfile", "-NonInteractive", "-Command"],
    "none": [],
}
HOST_EXEC = shlex.split(os.environ.get("WS_EXEC", "")) or DEFAULT_EXEC.get(SERVICES, [])
ADMIN_EMAIL = os.environ.get("WS_ADMIN_EMAIL", "admin@example.com")
ADMIN_PASSWORD = os.environ.get("WS_ADMIN_PASSWORD", "")
WIZARD_PASSED = os.environ.get("WS_WIZARD_PASSED", "").lower() == "true"
LICENSE = os.environ.get("WS_LICENSE", "")
LICENSE_FILE = os.environ.get("WS_LICENSE_FILE", "")
MAIL_SERVER = os.environ.get("WS_MAIL_SERVER", "").lower() == "true"
XMPP = os.environ.get("WS_XMPP", "")
EXPECTED_VERSION = os.environ.get("EXPECTED_VERSION", "")
START_TIMEOUT = int(os.environ.get("WS_START_TIMEOUT", "900"))
REMOTE_WEBDRIVER = os.environ.get("SELENIUM_REMOTE_URL", "")
SMOKE_ONLY = os.environ.get("SMOKE_ONLY", "")
SMOKE_SKIP = os.environ.get("SMOKE_SKIP", "")
ARTIFACTS = os.environ.get("SMOKE_ARTIFACTS", "")

# Components each edition ships; a check of a missing one is skipped, not failed
EDITIONS = {
    "WORKSPACE_ENTERPRISE": {"docs", "talk", "controlpanel"},
    "WORKSPACE": {"docs", "talk", "controlpanel"},
    "GROUPS": {"controlpanel"},
}
COMPONENTS = set(EDITIONS.get(EDITION, set())) | ({"mailserver"} if MAIL_SERVER else set())

CONVERT_TIMEOUT = 180   # seconds for a conversion through Docs
SAVE_TIMEOUT = 180      # seconds for an edited document to come back as a new version
FONTS_TIMEOUT = 600     # seconds for Docs to generate its fonts after a start
SETTLE_TIMEOUT = 300    # seconds for services to become active and stop restarting

# Unique per run and compared case-insensitively (the editor capitalizes the first letter)
MARKER = "smoke" + uuid.uuid4().hex[:12]

STATE = {}  # data passed between checks
CHECKS = []
SKIPPED = set()  # names of skipped checks: the checks that need them are skipped too
RESULTS = []  # (name, outcome, seconds) of every check that ran


class Skip(Exception):
    """The check does not apply to this installation."""


def check(*needs):
    """Registers a check; needs lists the components it requires."""
    def register(fn):
        fn.needs = needs
        CHECKS.append(fn)
        return fn
    return register


def need(key, producer):
    if producer not in {name for name, _, _ in RESULTS}:
        # A check left out by SMOKE_ONLY or SMOKE_SKIP still runs when another check depends on it
        run_check(next(fn for fn in CHECKS if fn.__name__ == producer))
    if producer in SKIPPED:
        raise Skip(f"depends on '{producer}', which was skipped")
    assert key in STATE, f"depends on '{producer}', which did not pass"
    return STATE[key]


def has_marker(text):
    return MARKER.lower() in text.lower()


# ------------------------------------------------------------------ HTTP

COOKIES = http.cookiejar.CookieJar()
OPENER = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(COOKIES))


def request(method, path, body=None, headers=None, timeout=60, auth=True):
    """Returns (status, bytes, final URL); redirects are followed, HTTP errors returned."""
    url = path if path.startswith("http") else WS_URL + path
    req = urllib.request.Request(url, data=body, method=method)
    req.add_header("User-Agent", "workspace-smoke-test")
    for name, value in (headers or {}).items():
        req.add_header(name, value)
    if auth and "token" in STATE:
        req.add_header("Authorization", STATE["token"])
    try:
        with OPENER.open(req, timeout=timeout) as response:
            content = response.read()
            # The portal gzips its script bundles even when the client does not ask for it
            if response.headers.get("Content-Encoding") == "gzip" or content[:2] == b"\x1f\x8b":
                content = gzip.decompress(content)
            return response.status, content, response.geturl()
    except urllib.error.HTTPError as error:
        return error.code, error.read(), url


def api(method, path, payload=None, expect=200, timeout=120, auth=True):
    """Calls /api/2.0 with a JSON body; returns the "response" field."""
    body = json.dumps(payload).encode() if payload is not None else None
    headers = {"Accept": "application/json"}
    if body is not None:
        headers["Content-Type"] = "application/json"
    status, content, _ = request(method, "/api/2.0/" + path.lstrip("/"), body, headers, timeout, auth)
    text = content.decode("utf-8", "replace")
    assert status == expect, f"{method} /api/2.0/{path}: HTTP {status}, expected {expect}: {text[:500]}"
    try:
        data = json.loads(text)
    except ValueError as error:
        raise AssertionError(f"{method} /api/2.0/{path}: not JSON: {text[:300]!r}") from error
    return data.get("response") if isinstance(data, dict) and "response" in data else data


def multipart(field, name, content, mime):
    boundary = "----smoke" + uuid.uuid4().hex
    head = (f"--{boundary}\r\nContent-Disposition: form-data; name=\"{field}\"; filename=\"{name}\"\r\n"
            f"Content-Type: {mime}\r\n\r\n").encode()
    return head + content + f"\r\n--{boundary}--\r\n".encode(), f"multipart/form-data; boundary={boundary}"


def wait_until(condition, timeout, interval, what):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        try:
            result = condition()
            if result:
                return result
        except Exception as error:  # noqa: BLE001 - keep polling, report the last error
            last = error
        time.sleep(interval)
    raise AssertionError(f"{what}: not done in {timeout}s" + (f" (last error: {last})" if last else ""))


def on_host(script, timeout=120):
    """Runs a script as root (administrator on Windows) on the Workspace host."""
    assert HOST_EXEC, "WS_SERVICES=none: no way to run commands on the host"
    return subprocess.run([*HOST_EXEC, script], capture_output=True, text=True, errors="replace", timeout=timeout)


# ------------------------------------------------------------------ fixtures

def zip_bytes(parts, stored_first=None):
    output = io.BytesIO()
    with ZipFile(output, "w", ZIP_DEFLATED) as archive:
        if stored_first:
            # ODF wants an uncompressed "mimetype" as the first entry
            archive.writestr(ZipInfo(stored_first[0]), stored_first[1], compress_type=ZIP_STORED)
        for name, text in parts.items():
            archive.writestr(name, text)
    return output.getvalue()


def make_docx(text=None):
    ct = "http://schemas.openxmlformats.org/package/2006/content-types"
    rels = "http://schemas.openxmlformats.org/package/2006/relationships"
    doc_rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    return zip_bytes({
        "[Content_Types].xml": f'''<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="{ct}">
<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
<Default Extension="xml" ContentType="application/xml"/>
<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
</Types>''',
        "_rels/.rels": f'''<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="{rels}">
<Relationship Id="rId1" Type="{doc_rel}/officeDocument" Target="word/document.xml"/>
</Relationships>''',
        "word/document.xml": f'''<?xml version="1.0" encoding="UTF-8"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
<w:body><w:p><w:r><w:t>{text or MARKER}</w:t></w:r></w:p><w:sectPr/></w:body>
</w:document>''',
    })


def make_odt():
    office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"
    return zip_bytes({
        "META-INF/manifest.xml": '''<?xml version="1.0" encoding="UTF-8"?>
<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">
<manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.text"/>
<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
</manifest:manifest>''',
        "content.xml": f'''<?xml version="1.0" encoding="UTF-8"?>
<office:document-content xmlns:office="{office}" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2">
<office:body><office:text><text:p>{MARKER}</text:p></office:text></office:body>
</office:document-content>''',
    }, stored_first=("mimetype", "application/vnd.oasis.opendocument.text"))


def docx_text(content):
    assert content[:2] == b"PK", f"not a zip archive: starts with {content[:8]!r}"
    with ZipFile(io.BytesIO(content)) as archive:
        xml = archive.read("word/document.xml").decode("utf-8", "replace")
    return re.sub(r"<[^>]+>", "", xml)


# ------------------------------------------------------------------ portal helpers

def portal_location():
    status, _, url = request("GET", "/", auth=False, timeout=60)
    return status, urllib.parse.urlparse(url).path.lower()


def password_hash_settings(page):
    """PBKDF2 settings the wizard hashes the password with, from the page or its scripts."""
    sources = [page]
    for src in re.findall(r'<script[^>]+src=["\']([^"\']+)', page):
        if "clientscript" in src.lower() or "masterresources" in src.lower():
            status, content, _ = request("GET", urllib.parse.urljoin(WS_URL + "/", src), auth=False)
            if status == 200:
                sources.append(content.decode("utf-8", "replace"))
    for text in sources:
        found = {name: re.search(name + r'["\']?\s*[:=]\s*["\']?([0-9A-Za-z]+)', text)
                 for name in ("PasswordHashSalt", "PasswordHashSize", "PasswordHashIterations")}
        if all(found.values()):
            return (found["PasswordHashSalt"].group(1), int(found["PasswordHashSize"].group(1)),
                    int(found["PasswordHashIterations"].group(1)))
    raise AssertionError("the wizard page does not carry PasswordHashSalt/Size/Iterations")


def read_license():
    """Returns the license as bytes and its fields, both empty when none is given; masks what identifies the customer."""
    content = LICENSE.encode()
    if not content and LICENSE_FILE:
        with open(LICENSE_FILE, "rb") as file:
            content = file.read()
    fields = json.loads(content.decode("utf-8-sig")) if content else {}
    if os.environ.get("GITHUB_ACTIONS") == "true":
        # GitHub masks the secret as a whole only, while the logs of the services may name a single field
        for name in ("customer_id", "signature", "resource_key"):
            if value := str(fields.get(name) or ""):
                print(f"::add-mask::{value}", flush=True)
    return content, fields


def upload_license(content):
    body, content_type = multipart("files[]", "license.lic", content, "application/octet-stream")
    status, content, _ = request("POST", "/ajaxupload.ashx?type=ASC.Web.Studio.HttpHandlers.LicenseUploader,ASC.Web.Studio",
                                 body, {"Content-Type": content_type}, auth=False)
    text = content.decode("utf-8", "replace")
    assert status == 200, f"license upload: HTTP {status}: {text[:300]}"
    result = json.loads(text)
    assert result.get("Success"), f"license upload refused: {result.get('Message')}"


def password_hash(password, salt, size, iterations):
    # Same as window.hashPassword: sjcl PBKDF2-HMAC-SHA256 with the salt as a UTF-8 string
    return hashlib.pbkdf2_hmac("sha256", password.encode(), salt.encode(), iterations, size // 8).hex()


def ajaxpro(path, method, payload):
    status, content, _ = request("POST", path, json.dumps(payload).encode(),
                                 {"Content-Type": "text/plain; charset=utf-8", "X-AjaxPro-Method": method},
                                 auth=False)
    text = content.decode("utf-8", "replace")
    assert status == 200, f"{method}: HTTP {status}: {text[:300]}"
    # AjaxPro answers with a JSON value, sometimes followed by ";/*" comments; a "/*" inside a string is followed by a quote
    text = re.sub(r';?/\*[^"]*$', "", text.strip())
    data = json.loads(text)
    if isinstance(data, dict) and data.get("error"):
        raise AssertionError(f"{method}: {data['error']}")
    return data.get("value", data) if isinstance(data, dict) else data


def download(file_id):
    status, content, _ = request("GET", f"/Products/Files/HttpHandlers/filehandler.ashx?action=download&fileid={file_id}",
                                 timeout=120)
    assert status == 200, f"download of file {file_id}: HTTP {status}"
    return content


def my_folder():
    if "my_folder" not in STATE:
        STATE["my_folder"] = api("GET", "files/@my")["current"]["id"]
    return STATE["my_folder"]


def upload(name, content, mime):
    body, content_type = multipart("file", name, content, mime)
    status, data, _ = request("POST", f"/api/2.0/files/{my_folder()}/upload", body,
                              {"Content-Type": content_type, "Accept": "application/json"}, timeout=180)
    text = data.decode("utf-8", "replace")
    assert status in (200, 201), f"upload {name}: HTTP {status}: {text[:300]}"
    return json.loads(text)["response"]


def delete_file(file_id):
    try:
        api("DELETE", f"files/file/{file_id}", {"deleteAfter": False, "immediately": True})
    except AssertionError as error:
        print(f"    cleanup: {error}")


# ------------------------------------------------------------------ 1. portal

def portal_page():
    # While the portal starts, nginx answers 502/503 or (Docker) a static page at "/"; the portal redirects to an .aspx page
    status, path = portal_location()
    return (status, path) if status == 200 and path.endswith(".aspx") else None


@check()
def portal_responds():
    """The portal answers with its own page once the warm-up is over."""
    status, path = wait_until(portal_page, START_TIMEOUT, 10, f"{WS_URL}/ redirecting to a portal page")
    print(f"    {WS_URL}/ -> {path}")
    STATE["start_path"] = path


@check()
def wizard_and_login():
    """A fresh portal goes through the wizard; then the owner logs in through the API."""
    global ADMIN_PASSWORD
    path = need("start_path", "portal_responds")
    if "wizard.aspx" in path:
        assert not WIZARD_PASSED, "the portal shows the wizard again: its data is lost"
        if not ADMIN_PASSWORD:
            ADMIN_PASSWORD = "Smoke-" + secrets.token_urlsafe(12)
            if os.environ.get("GITHUB_ACTIONS") == "true":
                print(f"::add-mask::{ADMIN_PASSWORD}", flush=True)
            # Masked in GitHub Actions; a local run needs it to log in or to rerun with WS_ADMIN_PASSWORD
            print(f"    owner password: {ADMIN_PASSWORD}", flush=True)
        status, page, _ = request("GET", "/Wizard.aspx", auth=False)
        assert status == 200, f"Wizard.aspx: HTTP {status}"
        page = page.decode("utf-8", "replace")
        if 'id="licenseKey"' in page:
            license_content, license_fields = read_license()
            if not license_content:
                raise Skip("the wizard asks for a license key (Enterprise without a license): set WS_LICENSE or WS_LICENSE_FILE")
            upload_license(license_content)
            # The portal accepts an expired license too, so the date explains the failures that follow
            print(f"    license uploaded, valid until {license_fields.get('end_date')}")
        salt, size, iterations = password_hash_settings(page)
        # The page names the AjaxPro handler of its EmailAndPasswordController
        handler = re.search(r"url:\s*'(/ajaxpro/[^']*emailandpassword[^']*)'", page, re.I)
        assert handler, "the wizard page has no AjaxPro handler of EmailAndPasswordController"
        result = ajaxpro(handler.group(1), "SaveData", {
            "email": ADMIN_EMAIL, "passwordHash": password_hash(ADMIN_PASSWORD, salt, size, iterations),
            "lng": "en-US", "promocode": "", "amiid": "", "subscribeFromSite": False,
        })
        assert isinstance(result, dict) and result.get("Status") == 1, f"wizard not completed: {result}"
        print(f"    wizard completed for {ADMIN_EMAIL}")
        _, after = portal_location()
        assert "wizard.aspx" not in after, "the portal still redirects to the wizard"
    else:
        assert ADMIN_PASSWORD, "the wizard is already passed: set WS_ADMIN_PASSWORD of the owner"
        print(f"    wizard already passed, logging in as {ADMIN_EMAIL}")
    data = api("POST", "authentication", {"userName": ADMIN_EMAIL, "password": ADMIN_PASSWORD}, expect=201, auth=False)
    assert data.get("token"), f"no token in the authentication answer: {data}"
    STATE["token"] = data["token"]
    me = api("GET", "people/@self")
    assert me.get("email", "").lower() == ADMIN_EMAIL.lower(), f"logged in as {me.get('email')}"
    STATE["me"] = me["id"]
    print(f"    logged in as {me.get('displayName')} ({me['id']})")


@check()
def version_info():
    """Versions of the components (an anonymous call); Docs must be connected where the edition ships it."""
    build = api("GET", "settings/version/build")
    print(f"    {build}")
    cs = build.get("communityServer") or ""
    assert cs, "communityServer version is empty"
    if EXPECTED_VERSION:
        assert cs.startswith(EXPECTED_VERSION), f"Community Server {cs}, expected {EXPECTED_VERSION}"
    if "docs" in COMPONENTS:
        assert build.get("documentServer"), "documentServer version is empty: the portal does not reach Docs"
    if "mailserver" in COMPONENTS:
        assert build.get("mailServer"), "mailServer version is empty"


# Product units count when enabled (ds-example is not); infrastructure ones whenever installed,
# Elasticsearch is disabled and started by onlyofficeIndex
SYSTEMD_SCRIPT = r"""
{ systemctl list-unit-files --type=service --no-legend 'monoserve*' 'onlyoffice*' 'ds-*' 'god.service' |
    awk '$2 == "enabled" {print $1}'
  systemctl list-unit-files --type=service --no-legend 'nginx.service' 'mysql.service' 'mysqld.service' \
    'redis.service' 'redis-server.service' 'elasticsearch.service' 'rabbitmq-server.service' 'postgresql.service' |
    awk '$2 == "enabled" || $2 == "disabled" {print $1}'
} | sort -u | while read -r unit; do
  echo "$unit $(systemctl is-active "$unit") $(systemctl show -p NRestarts --value "$unit")"
done
"""

# A container counts with its health status; failed units inside Community Server count too
DOCKER_SCRIPT = r"""
docker ps -a --filter name=onlyoffice --format '{{.Names}}' | while read -r name; do
  docker inspect -f "$name {{.State.Status}}{{if .State.Health}}/{{.State.Health.Status}}{{end}} {{.RestartCount}}" "$name"
done
docker exec onlyoffice-community-server systemctl list-units --type=service --state=failed --no-legend --plain 2>/dev/null |
  awk '{print "cs:" $1, "failed", 0}'
"""

WINDOWS_SCRIPT = r"""
$ProgressPreference = 'SilentlyContinue'
Get-Service | Where-Object { $_.StartType -eq 'Automatic' -and ($_.Name -like 'OnlyOffice*' -or $_.Name -like 'Ds*Svc' -or
  $_.Name -in 'W3SVC','Redis','RabbitMQ' -or $_.Name -like 'MySQL*' -or $_.Name -like 'elasticsearch*') } |
  ForEach-Object { '{0} {1} 0' -f $_.Name, $(if ($_.Status -eq 'Running') { 'active' } else { $_.Status.ToString().ToLower() }) }
"""


def service_states():
    script = {"systemd": SYSTEMD_SCRIPT, "docker": DOCKER_SCRIPT, "windows": WINDOWS_SCRIPT}[SERVICES]
    result = on_host(script)
    assert result.returncode == 0, f"service list: {result.stderr.strip()[:300]}"
    states = {}
    for line in result.stdout.splitlines():
        parts = line.split()
        if len(parts) >= 2:
            states[parts[0]] = (parts[1], parts[2] if len(parts) > 2 else "0")
    assert states, f"no Workspace services found on the host: {result.stdout.strip()[:300]} {result.stderr.strip()[:300]}"
    return states


@check()
def services_running():
    """Every enabled service is active and has stopped restarting (some restart while MySQL starts)."""
    if SERVICES == "none":
        raise Skip("WS_SERVICES=none")
    previous = None
    deadline = time.monotonic() + SETTLE_TIMEOUT
    while True:
        states = service_states()
        bad = sorted(name for name, (state, restarts) in states.items()
                     if state not in ("active", "running", "running/healthy")
                     or (previous and previous.get(name) != (state, restarts)))
        if (previous is not None and not bad) or time.monotonic() > deadline:
            break
        previous = states
        time.sleep(10)
    for name in sorted(states):
        print(f"    {'FAIL' if name in bad else 'ok  '} {name} {states[name][0]}")
    assert not bad, f"not running or restarting: {', '.join(bad)}"
    expected = {"systemd": ("monoserve.service", "onlyoffice"), "docker": ("onlyoffice-community-server",),
                "windows": ("W3SVC", "OnlyOffice")}[SERVICES]
    missing = [prefix for prefix in expected if not any(name.startswith(prefix) for name in states)]
    assert not missing, f"expected services are missing: {missing}"


# ------------------------------------------------------------------ 2. modules

@check()
def people_create_and_delete():
    need("token", "wizard_and_login")
    email = f"{MARKER}@example.com"
    # Names may hold letters only
    user = api("POST", "people", {"isVisitor": False, "email": email, "firstname": "Smoke", "lastname": "Tester"},
               expect=201)
    cleanup_errors = []
    try:
        found = api("GET", f"people/{user['id']}")
        assert found["email"].lower() == email, f"created {email}, read {found.get('email')}"
        print(f"    created and read {email}")
    finally:
        for method, path, payload in (("PUT", "people/status/Terminated", {"userIds": [user["id"]]}),
                                      ("DELETE", f"people/{user['id']}", None)):
            try:
                api(method, path, payload)
            except AssertionError as error:
                print(f"    cleanup: {error}")
                cleanup_errors.append(str(error))
    assert not cleanup_errors, f"the user was not deleted cleanly: {cleanup_errors}"
    status, _, _ = request("GET", f"/api/2.0/people/{user['id']}", headers={"Accept": "application/json"})
    assert status != 200, "the deleted user is still returned"


@check()
def documents_upload_and_download():
    need("token", "wizard_and_login")
    content = make_docx()
    file = upload(f"{MARKER}-upload.docx", content, "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
    try:
        print(f"    uploaded {file['title']} ({file['id']}, {file.get('pureContentLength', len(content))} bytes)")
        assert download(file["id"]) == content, "the downloaded file differs from the uploaded one"
    finally:
        delete_file(file["id"])


@check()
def projects_create_and_delete():
    me = need("me", "wizard_and_login")
    project = api("POST", "project", {"title": MARKER, "description": "smoke test", "responsibleId": me,
                                      "private": False, "notify": False}, expect=201)
    try:
        assert api("GET", f"project/{project['id']}")["title"] == MARKER, "the project reads back with another title"
        print(f"    project {project['id']}")
    finally:
        api("DELETE", f"project/{project['id']}")


@check()
def crm_contact_create_and_delete():
    need("token", "wizard_and_login")
    person = api("POST", "crm/contact/person", {"firstName": "Smoke", "lastName": MARKER}, expect=201)
    try:
        assert api("GET", f"crm/contact/{person['id']}")["lastName"] == MARKER, "the contact reads back changed"
        print(f"    contact {person['id']}")
    finally:
        api("DELETE", f"crm/contact/{person['id']}")


@check()
def mail_module():
    """The mail module answers (its tables exist); with a Mail Server, the server is connected."""
    need("token", "wizard_and_login")
    accounts = api("GET", "mail/accounts")
    print(f"    mail accounts: {len(accounts)}")
    if "mailserver" in COMPONENTS:
        info = api("GET", "mailserver/serverinfo/get")
        print(f"    mail server: {info}")
        assert info, "no Mail Server is connected"


@check()
def calendar_caldav():
    """A new calendar is created in Radicale; its CalDAV URL answers to the owner's credentials."""
    need("token", "wizard_and_login")
    calendar = api("POST", "calendar", {
        "name": MARKER, "description": "", "textColor": "#000000", "backgroundColor": "#87cefa",
        "timeZone": "UTC", "alertType": 0, "sharingOptions": [], "iCalUrl": "", "isTodo": 0,
    }, expect=201)
    calendar_id = calendar.get("objectId") or calendar.get("id")
    try:
        dav = api("GET", f"calendar/{calendar_id}/caldavurl")
        url = dav.get("data") if isinstance(dav, dict) else dav
        assert url and url.startswith("http"), f"no CalDAV URL: {dav}"
        # The link names the portal host; ask the same server through WS_URL
        path = urllib.parse.urlparse(url).path
        credentials = base64.b64encode(f"{ADMIN_EMAIL}:{ADMIN_PASSWORD}".encode()).decode()
        status, body, _ = request("PROPFIND", path, b'<?xml version="1.0"?><propfind xmlns="DAV:"><prop><displayname/></prop></propfind>',
                                  {"Depth": "0", "Content-Type": "application/xml", "Authorization": "Basic " + credentials},
                                  auth=False)
        text = body.decode("utf-8", "replace")
        assert status == 207, f"PROPFIND {path}: HTTP {status}: {text[:300]}"
        assert MARKER in text, f"PROPFIND {path} does not show the calendar name: {text[:300]}"
        print(f"    CalDAV {path}: 207")
    finally:
        api("DELETE", f"calendar/{calendar_id}")


# ------------------------------------------------------------------ 3. integrations

@check("docs")
def docs_conversion():
    """An ODT uploaded to the portal is converted to DOCX by Docs and keeps its text."""
    need("token", "wizard_and_login")
    source = upload(f"{MARKER}.odt", make_odt(), "application/vnd.oasis.opendocument.text")
    target = f"{MARKER}.docx".lower()
    created = []
    try:
        # The portal may already convert on upload; then this call adds nothing and the status list stays empty
        api("PUT", f"files/file/{source['id']}/checkconversion")
        last = {}

        def converted():
            status = api("GET", f"files/file/{source['id']}/checkconversion?start=false")
            last["status"] = status
            errors = [item["error"] for item in status or [] if item.get("error")]
            if errors:
                return {"error": errors[0]}
            files = api("GET", "files/@my").get("files", [])
            return next((file for file in files if file["title"].lower() == target), None)

        try:
            result = wait_until(converted, CONVERT_TIMEOUT, 3, f"{target} in My documents")
        except AssertionError:
            print(f"    last conversion status: {last.get('status')}")
            raise
        assert "error" not in result, f"conversion error: {result.get('error')}"
        created.append(result["id"])
        text = docx_text(download(result["id"]))
        assert has_marker(text), f"the converted DOCX lost the text: {text[:200]!r}"
        print(f"    {source['title']} -> {result['title']}")
    finally:
        for file_id in [source["id"], *created]:
            delete_file(file_id)


LOADED_JS = """
var sdk = document.getElementById('editor_sdk');
var masks = [].filter.call(document.querySelectorAll('.loadmask, .asc-loadmask'),
                           function (m) { return m.offsetParent !== null; });
return document.readyState === 'complete' && !!sdk && !!sdk.querySelector('canvas') && masks.length === 0;
"""

VISIBLE_DIALOGS_JS = """
return [].filter.call(document.querySelectorAll('.asc-window'), function (w) { return w.offsetParent !== null; })
         .map(function (w) { return w.innerText.replace(/\\s+/g, ' ').slice(0, 200); });
"""


def make_driver():
    try:
        from selenium import webdriver
        from selenium.webdriver.chrome.options import Options
    except ImportError as error:
        raise AssertionError("selenium is not installed (pip install selenium)") from error
    options = Options()
    for argument in ("--headless=new", "--no-sandbox", "--disable-dev-shm-usage", "--window-size=1920,1080"):
        options.add_argument(argument)
    options.set_capability("goog:loggingPrefs", {"browser": "ALL"})
    options.set_capability("unhandledPromptBehavior", "accept")
    if REMOTE_WEBDRIVER:
        return webdriver.Remote(command_executor=REMOTE_WEBDRIVER, options=options)
    return webdriver.Chrome(options=options)


def dump_page(driver):
    try:
        print(f"    URL: {driver.current_url}")
        for entry in driver.get_log("browser")[-30:]:
            print(f"    [{entry.get('level')}] {entry.get('message')}")
    except Exception as error:  # noqa: BLE001 - diagnostics must not hide the failure
        print(f"    could not collect browser diagnostics: {error}")


def screenshot(driver, name):
    if not ARTIFACTS:
        return
    os.makedirs(ARTIFACTS, exist_ok=True)
    path = os.path.join(ARTIFACTS, f"{name}.png")
    try:
        driver.save_screenshot(path)
        print(f"    screenshot: {path}")
    except Exception as error:  # noqa: BLE001 - diagnostics must not hide the failure
        print(f"    could not save a screenshot: {error}")


def dismiss_dialogs(driver):
    """Closes notices that may cover the editor (e.g. license messages)."""
    from selenium.webdriver.common.by import By
    for _ in range(5):
        buttons = [b for b in driver.find_elements(By.CSS_SELECTOR, "button.dlg-btn[result='ok']") if b.is_displayed()]
        if not buttons:
            break
        text = driver.execute_script("var w = arguments[0].closest('.asc-window'); return w ? w.innerText : '';",
                                     buttons[-1])
        print(f"    dismissed dialog: {' '.join((text or '').split())[:200]!r}")
        driver.execute_script("arguments[0].click();", buttons[-1])
        time.sleep(1)


def open_editor(driver, file_id, attempts=3, timeout=90):
    from selenium.webdriver.common.by import By
    from selenium.webdriver.support import expected_conditions as EC
    from selenium.webdriver.support.ui import WebDriverWait

    driver.get(f"{WS_URL}/Products/Files/DocEditor.aspx?fileid={file_id}")
    for attempt in range(1, attempts + 1):
        if attempt > 1:
            print(f"    editor not loaded, reload (attempt {attempt})")
            driver.switch_to.default_content()
            driver.refresh()
        WebDriverWait(driver, 90).until(EC.frame_to_be_available_and_switch_to_it((By.NAME, "frameEditor")))
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                if driver.execute_script(LOADED_JS):
                    time.sleep(2)
                    dismiss_dialogs(driver)
                    return
            except Exception:  # noqa: BLE001 - the frame may be reloading
                pass
            time.sleep(1)
    raise AssertionError(f"the editor did not load in {attempts} attempts of {timeout}s")


def fonts_generating():
    # The processes of a container are visible on the host; [s] keeps the pattern from matching the grep itself
    return on_host("grep -qs 'generate-allfont[s]' /proc/[0-9]*/cmdline").returncode == 0


def wait_for_docs_fonts():
    """Docs before 10.1 restarts docservice after the font generation of its start, which loses the open edits (Bug 86199)."""
    if SERVICES not in ("docker", "systemd"):
        return
    started = time.monotonic()
    wait_until(lambda: not fonts_generating(), FONTS_TIMEOUT, 2, "the font generation of Docs")
    print(f"    waited {time.monotonic() - started:.0f}s for the fonts of Docs")


@check("docs")
def editor_docx_edit_and_save():
    """Types into a docx in the Docs editor opened from the portal; closing it must save a new version."""
    need("token", "wizard_and_login")
    from selenium.webdriver.common.action_chains import ActionChains
    from selenium.webdriver.common.by import By

    wait_for_docs_fonts()
    file = upload(f"{MARKER}-edit.docx", make_docx("original text"), "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
    try:
        driver = make_driver()
        try:
            # The portal page and the API share the auth cookie
            driver.get(f"{WS_URL}/robots.txt")
            driver.add_cookie({"name": "asc_auth_key", "value": STATE["token"], "path": "/"})
            open_editor(driver, file["id"])
            print(f"    editor loaded for {file['title']}")
            driver.find_element(By.ID, "editor_sdk").click()
            time.sleep(5)
            ActionChains(driver).send_keys(MARKER + " ").perform()
            time.sleep(5)
            screenshot(driver, "docx-after-typing")
            # Leave the editor the way a user does; Docs saves after the last editor disconnects
            driver.switch_to.default_content()
            driver.get("about:blank")
            time.sleep(3)
        except Exception:
            dump_page(driver)
            screenshot(driver, "docx-failure")
            raise
        finally:
            driver.quit()

        def saved():
            info = api("GET", f"files/file/{file['id']}")
            return info if int(info.get("version", 1)) > 1 and has_marker(docx_text(download(file["id"]))) else None

        info = wait_until(saved, SAVE_TIMEOUT, 5, "a new version containing the typed text")
        print(f"    saved as version {info['version']}")
    finally:
        delete_file(file["id"])


@check("talk")
def talk_server():
    """The Talk server opens a session over BOSH, the way the web chat of the portal does; WS_XMPP adds plain XMPP."""
    domain = urllib.parse.urlparse(WS_URL).hostname
    body = (f"<body rid='{secrets.randbelow(10 ** 9)}' to='{domain}' xml:lang='en' wait='10' hold='1' ver='1.6' "
            "xmpp:version='1.0' xmlns='http://jabber.org/protocol/httpbind' xmlns:xmpp='urn:xmpp:xbosh'/>").encode()
    # The IIS handler on Windows answers 500 without an Accept header, which browsers always send
    status, content, _ = request("POST", "/addons/talk/http-poll/httppoll.ashx", body,
                                 {"Content-Type": "text/xml; charset=utf-8", "Accept": "*/*"}, auth=False, timeout=60)
    text = content.decode("utf-8", "replace")
    assert status == 200, f"BOSH: HTTP {status}: {text[:300]}"
    assert "sid=" in text and "type='terminate'" not in text and 'type="terminate"' not in text, \
        f"BOSH did not open a session: {text[:300]!r}"
    print(f"    BOSH: {text[:160]!r}")
    if not XMPP:
        return
    host, _, port = XMPP.rpartition(":")
    with socket.create_connection((host, int(port)), timeout=30) as connection:
        connection.sendall((f"<?xml version='1.0'?><stream:stream to='{domain}' xmlns='jabber:client' "
                            "xmlns:stream='http://etherx.jabber.org/streams' version='1.0'>").encode())
        connection.settimeout(30)
        answer = b""
        while b"stream:features" not in answer and b"</stream:stream>" not in answer and len(answer) < 65536:
            chunk = connection.recv(4096)
            if not chunk:
                break
            answer += chunk
    text = answer.decode("utf-8", "replace")
    assert "<stream:stream" in text, f"no XMPP stream from {host}:{port}: {text[:300]!r}"
    print(f"    {host}:{port}: {text[:160]!r}")


@check("controlpanel")
def control_panel():
    need("token", "wizard_and_login")
    status, content, url = request("GET", "/controlpanel/", headers={"Cookie": f"asc_auth_key={STATE['token']}"})
    text = content.decode("utf-8", "replace")
    assert status == 200, f"/controlpanel/: HTTP {status} ({url})"
    assert "controlpanel" in text.lower(), f"/controlpanel/ is not the Control Panel: {text[:200]!r}"
    print(f"    /controlpanel/ -> {urllib.parse.urlparse(url).path}")


# ------------------------------------------------------------------ runner

def run_check(fn):
    """Runs one check, prints its outcome and records it in RESULTS."""
    name = fn.__name__
    started = time.monotonic()
    print(f"--- {name}", flush=True)
    try:
        missing = [component for component in fn.needs if component not in COMPONENTS]
        if missing:
            raise Skip(f"{EDITION} has no {', '.join(missing)}")
        fn()
        outcome = "PASS"
    except Skip as reason:
        outcome = "SKIP"
        SKIPPED.add(name)
        print(f"    {reason}")
    except Exception:  # noqa: BLE001 - report every failure and keep going
        outcome = "FAIL"
        traceback.print_exc()
    took = time.monotonic() - started
    RESULTS.append((name, outcome, took))
    print(f"{outcome} {name} ({took:.1f}s)\n", flush=True)


def main():
    if SERVICES not in DEFAULT_EXEC:
        print(f"WS_SERVICES must be one of {', '.join(DEFAULT_EXEC)}, not {SERVICES!r}", file=sys.stderr)
        return 2
    if EDITION not in EDITIONS:
        print(f"WS_EDITION must be one of {', '.join(EDITIONS)}, not {EDITION!r}", file=sys.stderr)
        return 2
    if ADMIN_PASSWORD and os.environ.get("GITHUB_ACTIONS") == "true":
        print(f"::add-mask::{ADMIN_PASSWORD}", flush=True)
    print(f"Workspace: {WS_URL}, edition: {EDITION}, components: {', '.join(sorted(COMPONENTS)) or '-'}, "
          f"services: {SERVICES} via {shlex.join(HOST_EXEC) or '-'}, marker: {MARKER}\n", flush=True)
    for fn in CHECKS:
        name = fn.__name__
        if (SMOKE_ONLY and not re.search(SMOKE_ONLY, name)) or (SMOKE_SKIP and re.search(SMOKE_SKIP, name)):
            continue
        if name not in {done for done, _, _ in RESULTS}:
            run_check(fn)
    results = RESULTS

    failed = [name for name, outcome, _ in results if outcome == "FAIL"]
    skipped = [name for name, outcome, _ in results if outcome == "SKIP"]
    print(f"{len(results) - len(failed) - len(skipped)} passed, {len(failed)} failed, {len(skipped)} skipped")
    for name in failed:
        print(f"  FAIL {name}")

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as file:
            file.write(f"### Smoke tests ({os.environ.get('SMOKE_TITLE', EDITION)})\n"
                       "| check | result | time |\n|---|---|---|\n")
            for name, outcome, took in results:
                icon = {"PASS": "✅", "FAIL": "❌"}.get(outcome, "➖")
                file.write(f"| `{name}` | {icon} {outcome} | {took:.1f}s |\n")
    return 1 if failed or not results else 0


if __name__ == "__main__":
    sys.exit(main())
