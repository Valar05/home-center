#!/usr/bin/env python3
# Owner terminal only. Credentials never passed as command-line arguments or written to disk.
import getpass,hashlib,json,re,secrets,subprocess,sys
project='home-center-dclar'
email=input('Home Center owner email: ').strip().lower()
if not re.fullmatch(r'[^@\s]+@[^@\s]+',email):sys.exit('Invalid owner email')
owner=hashlib.sha256(email.encode()).hexdigest()
for platform in ('youtube','instagram'):
 if input(f'Enroll/replace {platform} credentials? Type YES: ')!='YES':continue
 c={'owner':owner,'platform':platform,'accountId':input('Verified provider account ID: ').strip()}
 if platform=='youtube':
  if not re.fullmatch(r'UC[A-Za-z0-9_-]{22}',c['accountId']):sys.exit('Invalid YouTube channel ID')
  c.update(clientId=input('OAuth client ID: ').strip(),clientSecret=getpass.getpass('OAuth client secret: '),refreshToken=getpass.getpass('OAuth refresh token: '))
 else:
  if not re.fullmatch(r'\d{1,32}',c['accountId']):sys.exit('Invalid Instagram account ID')
  c.update(apiVersion=input('Approved Graph API version (vNN.N): ').strip(),accessToken=getpass.getpass('Instagram access token: '))
  if not re.fullmatch(r'v\d+\.\d+',c['apiVersion']):sys.exit('Invalid version')
 key=getpass.getpass('Existing approval key, or blank to generate (retain securely): ')
 if not key:key=secrets.token_hex(32);print('Save this approval key in your password manager:',key)
 if not re.fullmatch(r'[a-f0-9]{64}',key):sys.exit('Invalid approval key')
 c['approvalKey']=key
 if not all(c.values()):sys.exit('Missing credential')
 name='creator-'+owner[:32]+'-'+platform
 result=subprocess.run(['gcloud','secrets','describe',name,'--project',project],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
 if result.returncode:subprocess.run(['gcloud','secrets','create',name,'--replication-policy=automatic','--project',project],check=True)
 subprocess.run(['gcloud','secrets','versions','add',name,'--data-file=-','--project',project],input=json.dumps(c).encode(),check=True)
 print('Secret version written:',name,'; runtime IAM and live account verification still required.')
