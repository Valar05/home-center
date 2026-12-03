#!/usr/bin/env python3
"""Owner-only YouTube enrollment for the Home Center Firebase project."""
import base64
import getpass
import hashlib
import json
import re
import secrets
import subprocess
import sys
import urllib.parse
import urllib.request
import urllib.error
import hmac

PROJECT = "home-center-dclar"
REGION = "us-central1"
EMAIL = "dclarke1005@gmail.com"
CALLBACK = "https://us-central1-home-center-dclar.cloudfunctions.net/homeCenterMcp/oauth/google-callback"
SCOPES = ["openid", "email",
    "https://www.googleapis.com/auth/youtube.force-ssl",
    "https://www.googleapis.com/auth/youtube.upload",
    "https://www.googleapis.com/auth/yt-analytics.readonly",
    "https://www.googleapis.com/auth/yt-analytics-monetary.readonly"]
APIS = ["youtube.googleapis.com", "youtubeanalytics.googleapis.com", "youtubereporting.googleapis.com"]

def gc(*args, data=None):
    p = subprocess.run(["gcloud", *args, "--project", PROJECT, "--quiet"],
        input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if p.returncode:
        # Do not print command input, provider tokens or secret payloads.
        raise RuntimeError("gcloud operation failed: " + " ".join(args[:3]))
    return p.stdout

def request(url, token=None, fields=None):
    headers = {"Accept": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = None
    if fields is not None:
        data = urllib.parse.urlencode(fields).encode()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    req = urllib.request.Request(url, data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=35) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        raise RuntimeError("Google API returned HTTP " + str(e.code)) from None

def main():
    owner = hashlib.sha256(EMAIL.encode()).hexdigest()
    name = "creator-" + owner[:32] + "-youtube"
    # Require owner identity and an explicit confirmation, before changing cloud state.
    active = gc("auth", "list", "--filter=status:ACTIVE", "--format=value(account)").decode().strip()
    if active.lower() != EMAIL:
        raise RuntimeError("Use the project owner's gcloud account: " + EMAIL)
    print("Enroll YouTube in " + PROJECT + " for " + EMAIL)
    print("Enables three official YouTube APIs; grants access only to the creator secret.")
    if input("Type ENROLL to continue: ") != "ENROLL":
        return
    gc("services", "enable", *APIS)
    client_id = gc("secrets", "versions", "access", "latest", "--secret=GOOGLE_OAUTH_CLIENT_ID").decode().strip()
    client_secret = gc("secrets", "versions", "access", "latest", "--secret=GOOGLE_OAUTH_CLIENT_SECRET").decode().strip()
    config = json.loads(gc("functions", "describe", "homeCenterMcp", "--gen2", "--region="+REGION, "--format=json"))
    worker = json.loads(gc("functions", "describe", "creatorScheduleTick", "--gen2", "--region="+REGION, "--format=json"))
    accounts = {config["serviceConfig"]["serviceAccountEmail"], worker["serviceConfig"]["serviceAccountEmail"]}
    callback = config["serviceConfig"].get("environmentVariables", {}).get("HOME_CENTER_MCP_GOOGLE_CALLBACK") or CALLBACK
    if callback != CALLBACK:
        raise RuntimeError("Unexpected existing OAuth callback; enrollment stopped.")
    state = secrets.token_urlsafe(32)
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    url = "https://accounts.google.com/o/oauth2/v2/auth?" + urllib.parse.urlencode({
        "client_id": client_id, "redirect_uri": callback, "response_type": "code",
        "scope": " ".join(SCOPES), "access_type": "offline", "prompt": "consent",
        "login_hint": EMAIL, "state": state, "code_challenge": challenge,
        "code_challenge_method": "S256"})
    print("\nOpen this Google consent URL in Chrome:\n" + url)
    print("\nAfter approval the existing callback will display invalid_oauth_state.")
    print("Copy the full URL from the browser address bar into THIS terminal only.")
    raw = getpass.getpass("Callback URL (hidden): ").strip()
    parsed = urllib.parse.urlsplit(raw)
    if (parsed.scheme, parsed.netloc, parsed.path) != (urllib.parse.urlsplit(callback).scheme, urllib.parse.urlsplit(callback).netloc, urllib.parse.urlsplit(callback).path):
        raise RuntimeError("Unexpected callback URL")
    q = urllib.parse.parse_qs(parsed.query)
    if q.get("error") or not hmac.compare_digest(q.get("state", [""])[0], state) or len(q.get("code", [])) != 1:
        raise RuntimeError("Consent failed or callback state invalid")
    tokens = request("https://oauth2.googleapis.com/token", fields={
        "code": q["code"][0], "client_id": client_id, "client_secret": client_secret,
        "redirect_uri": callback, "grant_type": "authorization_code", "code_verifier": verifier})
    refresh = tokens.get("refresh_token")
    access = tokens.get("access_token")
    if not refresh or not access:
        raise RuntimeError("Google did not return offline credentials")
    granted = set(tokens.get("scope", "").split())
    required = set(SCOPES[2:4] + [SCOPES[4]])
    if not required.issubset(granted):
        raise RuntimeError("Required YouTube permissions were not granted")
    who = request("https://openidconnect.googleapis.com/v1/userinfo", token=access)
    if who.get("email", "").lower() != EMAIL or who.get("email_verified") is not True:
        raise RuntimeError("Wrong Google account")
    channels = request("https://www.googleapis.com/youtube/v3/channels?part=id,snippet&mine=true&maxResults=50", token=access).get("items", [])
    channels = [c for c in channels if re.fullmatch(r"UC[A-Za-z0-9_-]{22}", c.get("id",""))]
    if not channels:
        raise RuntimeError("No owned YouTube channel found")
    for i,c in enumerate(channels,1):
        print(i, c["snippet"]["title"], c["id"])
    choice = int(input("Select channel number: "))
    if not 1 <= choice <= len(channels):
        raise RuntimeError("Invalid selection")
    account_id = channels[choice-1]["id"]
    existing_names = gc("secrets", "list", "--filter=name:"+name, "--format=value(name)").decode().splitlines()
    exists = any(x.rsplit("/",1)[-1]==name for x in existing_names)
    if exists:
        old = json.loads(gc("secrets", "versions", "access", "latest", "--secret="+name))
        if old.get("owner")!=owner or old.get("platform")!="youtube" or old.get("accountId")!=account_id:
            raise RuntimeError("Existing enrollment identity mismatch; no replacement performed")
        key=old.get("approvalKey","")
        if not re.fullmatch(r"[a-f0-9]{64}",key):
            raise RuntimeError("Existing approval key invalid")
    else:
        key=secrets.token_hex(32)
        gc("secrets","create",name,"--replication-policy=automatic")
    for sa in sorted(accounts):
        gc("secrets","add-iam-policy-binding",name,"--member=serviceAccount:"+sa,"--role=roles/secretmanager.secretAccessor")
    payload={"owner":owner,"platform":"youtube","accountId":account_id,"clientId":client_id,"clientSecret":client_secret,"refreshToken":refresh,"approvalKey":key}
    gc("secrets","versions","add",name,"--data-file=-",data=json.dumps(payload).encode())
    check=json.loads(gc("secrets","versions","access","latest","--secret="+name))
    if check!=payload:
        raise RuntimeError("Credential readback mismatch")
    refreshed=request("https://oauth2.googleapis.com/token",fields={"client_id":client_id,"client_secret":client_secret,"refresh_token":refresh,"grant_type":"refresh_token"})
    readback=request("https://www.googleapis.com/youtube/v3/channels?part=id&mine=true",token=refreshed["access_token"])
    if not any(c.get("id")==account_id for c in readback.get("items",[])):
        raise RuntimeError("Refresh-token channel verification failed")
    if not exists:
        print("New approval key (save in your password manager; do not paste into chat):",key)
    print(json.dumps({"status":"ENROLLED_PROVIDER_VERIFIED","project":PROJECT,"channelId":account_id,"secret":name,"runtimeAccessGranted":True,"mcpHealthCheckPending":True}))

if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, ValueError, KeyError, OSError) as e:
        print("Enrollment stopped:",str(e),file=sys.stderr)
        sys.exit(1)
