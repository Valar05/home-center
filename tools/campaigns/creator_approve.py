#!/usr/bin/env python3
# Owner-only approval, no credential persistence. Run in a real Termux tty.
import argparse, json, hashlib, hmac, getpass, time, re, sys
p=argparse.ArgumentParser();p.add_argument('operation');p.add_argument('request_id');p.add_argument('payload_file');p.add_argument('--email',required=True);a=p.parse_args()
allowed={'creator.youtube.bulk.ensure','creator.schedule.create','creator.schedule.cancel','creator.youtube.video.update','creator.youtube.schedule','creator.youtube.comment.reply','creator.instagram.comment.reply','creator.youtube.upload','creator.instagram.container.create','creator.instagram.container.publish'}
if a.operation not in allowed or not re.fullmatch(r'[A-Za-z0-9_-]{16,100}',a.request_id):sys.exit('Unsupported operation or request ID')
with open(a.payload_file,encoding='utf8') as f: payload=json.load(f)
# JS canonical number encoding is intentionally avoided for approval payloads.
def check(x):
 if isinstance(x,dict):
  if any(not isinstance(k,str) or not k.isascii() for k in x):raise ValueError('ASCII field names only')
  for v in x.values():check(v)
 elif isinstance(x,list):
  for v in x:check(v)
 elif not isinstance(x,(str,bool,type(None))):raise ValueError('Use strings for numbers in mutation payload')
check(payload)
print(json.dumps({'operation':a.operation,'requestId':a.request_id,'payload':payload},ensure_ascii=False,indent=2))
if input('Type APPROVE to authorize these exact effects: ')!='APPROVE':sys.exit('Not approved')
key=getpass.getpass('Owner approval key (64 hex characters): ')
if not re.fullmatch('[a-f0-9]{64}',key):sys.exit('Invalid key')
owner=hashlib.sha256(a.email.strip().lower().encode()).hexdigest();expires=int(time.time()*1000)+600000
body=json.dumps(dict(owner=owner,operation=a.operation,requestId=a.request_id,payload=payload,expiresAt=expires),sort_keys=True,separators=(',',':'),ensure_ascii=False).encode()
sig=hmac.new(bytes.fromhex(key),body,hashlib.sha256).hexdigest()
print(json.dumps({'operation':a.operation,'args':{'requestId':a.request_id,'payload':payload,'approval':{'expiresAt':expires,'signature':sig}}},ensure_ascii=False))
