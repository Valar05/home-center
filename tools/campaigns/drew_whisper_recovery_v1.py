#!/usr/bin/env python3
"""Drew whisper recovery v1.0.0. Run on Termux; no installs or live service mutation."""
import argparse,base64,hashlib,json,subprocess,sys,re
WORKER=r'''
import os,sys,json,hashlib,traceback,subprocess,shutil,datetime,wave
from pathlib import Path
os.environ['HF_HUB_OFFLINE']='1'
os.environ['TRANSFORMERS_OFFLINE']='1'
root=Path(os.environ['LOCALAPPDATA'])
out=Path(__file__).parent
def digest(p):
 h=hashlib.sha256()
 with open(p,'rb') as f:
  for b in iter(lambda:f.read(1048576),b''):h.update(b)
 return h.hexdigest().upper()
def save(name,obj):
 p=out/name; t=p.with_suffix('.tmp');t.write_text(json.dumps(obj,indent=2),encoding='utf8');t.replace(p)
def status(phase,**kw):
 save('status.json',dict(phase=phase,utc=datetime.datetime.now(datetime.timezone.utc).isoformat(),**kw))
def run():
 import numpy as np
 import torch
 from pocket_tts import TTSModel,export_model_state
 import importlib.metadata
 ff=shutil.which('ffmpeg')
 if not ff:raise RuntimeError('EXISTING_FFMPEG_NOT_FOUND')
 approved='B99EB2E16612E8B8C3E3A96F74BD631676CC79071779537FD94C564DB5796BE5'
 base=root/'DrewVoice'/'factory-v1'/'F2D451E6BF4FE2CDD6F8B2AFBE0D7B32E04E323463228FEAC1D187A27D08BD79'
 candidates=[base/'original.wav',base/'reference.wav']
 source=next((p for p in candidates if p.is_file()),None)
 if source is None:raise RuntimeError('CANONICAL_DREW_REFERENCE_MISSING: '+str(base))
 # Never silently select another performance or a different Ritsu voice.
 status('locating_control',source=str(source),sourceSha256=digest(source))
 control=None
 # Read known voice asset directories first, then the existing Pocket checkout and local app data.
 dirs=[Path.home()/'Documents'/'Codex'/'Venice'/'PocketTTS',root/'RitsuASMR',root/'RitsuVoice',root/'RitsuPocket',root]
 seen=set()
 for d in dirs:
  if not d.is_dir():continue
  for p in d.rglob('*.safetensors'):
   if p in seen:continue
   seen.add(p)
   try:
    if digest(p)==approved:control=p;break
   except OSError:continue
  if control:break
 if not control:raise RuntimeError('APPROVED_RITSU_STATE_NOT_FOUND')
 src_hash=digest(source)
 def ffmpeg(args):
  p=subprocess.run([ff,'-nostdin','-hide_banner','-v','error',*args],capture_output=True,timeout=180)
  if p.returncode:raise RuntimeError(p.stderr.decode(errors='replace')[-1000:])
  return p.stdout
 # Probe original stereo before selecting mono. Keep original reference intact.
 raw=ffmpeg(['-i',str(source),'-t','60','-f','f32le','-acodec','pcm_f32le','-ac','2','-ar','24000','-'])
 x=np.frombuffer(raw,dtype='<f4').reshape(-1,2)
 if len(x)<24000 or not np.isfinite(x).all():raise RuntimeError('INVALID_REFERENCE_AUDIO')
 def stats(y):
  a=np.asarray(y,dtype=np.float64)
  rms=float(np.sqrt(np.mean(a*a)))
  return {'seconds':len(a)/24000,'peak':float(np.max(np.abs(a))),'rmsDbFS':20*np.log10(max(rms,1e-12)),'clipFraction':float(np.mean(np.abs(a)>=0.999))}
 l,r=x.T
 corr=float(np.corrcoef(l,r)[0,1]) if np.std(l)>0 and np.std(r)>0 else None
 m=x.mean(axis=1)
 phaseRisk=np.sqrt(np.mean(m*m))<0.5*max(np.sqrt(np.mean(l*l)),np.sqrt(np.mean(r*r)))
 if phaseRisk:m=l if np.sqrt(np.mean(l*l))>=np.sqrt(np.mean(r*r)) else r
 def norm(y):
  rms=float(np.sqrt(np.mean(y*y)));peak=float(np.max(np.abs(y)))
  if rms<1e-7:raise RuntimeError('SILENT_REFERENCE')
  gain=min(10**(-23/20)/rms,0.89/max(peak,1e-9),10**(24/20))
  return y*gain
 def write(p,y):
  with wave.open(str(p),'wb') as w:
   w.setnchannels(1);w.setsampwidth(2);w.setframerate(24000)
   w.writeframes(np.rint(np.clip(y,-1,32767/32768)*32768).astype('<i2').tobytes())
 def read(p):
  with wave.open(str(p),'rb') as w:
   if (w.getnchannels(),w.getsampwidth(),w.getframerate())!=(1,2,24000):raise RuntimeError('WAV_FORMAT')
   return np.frombuffer(w.readframes(w.getnframes()),dtype='<i2').astype(np.float32)/32768
 # Fixed excerpt for A/B/C so only treatment changes. D chooses a stronger continuous excerpt.
 n=min(len(m),15*24000); a=m[:n]
 if len(a)<3*24000:raise RuntimeError('REFERENCE_TOO_SHORT')
 refs={}
 for label,y in [('A_original_excerpt',a),('B_gain_only',norm(a))]:
  p=out/(label+'.wav');write(p,y);refs[label]=p
 # Gentle stationary noise attenuation; preserve breath and avoid pitch changes.
 for label,y in [('C_gentle_cleanup',a),('D_selected_excerpt',m[max(0,max(range(0,max(1,len(m)-n+1),24000),key=lambda i:float(np.mean(m[i:i+n]**2)))):][:n])]:
  p=out/(label+'.wav');tmp=out/(label+'_pre.wav');write(tmp,norm(y))
  ffmpeg(['-y','-i',str(tmp),'-af','highpass=f=55,afftdn=nr=5:nf=-55','-ac','1','-ar','24000','-c:a','pcm_s16le',str(p)])
  write(p,norm(read(p)));refs[label]=p
 receipt={'source':str(source),'sourceSha256':src_hash,'control':str(control),'controlSha256':digest(control),'pocketVersion':importlib.metadata.version('pocket-tts'),'python':sys.executable,'sourceStats':{'left':stats(l),'right':stats(r),'stereoCorrelation':corr,'phaseRisk':bool(phaseRisk),'quietFrameRmsDbFS':float(20*np.log10(max(1e-12,np.percentile([np.sqrt(np.mean(m[i:i+480]**2)) for i in range(0,len(m)-480,480)],10))))},'references':{k:{'sha256':digest(p),'stats':stats(read(p))} for k,p in refs.items()},'auditions':{},'text':'Come here, sweetheart. There is nothing you need to do right now. I thought we could sit together for a little while and enjoy the quiet.','seed':42,'modelLanguage':'english','outputRate':24000}
 save('receipt.json',receipt)
 status('loading_existing_model')
 model=TTSModel.load_model(language='english')
 if int(model.config.mimi.sample_rate)!=24000:raise RuntimeError('MODEL_RATE_MISMATCH')
 all_audio=[]
 for label,p in [('Ritsu_control',control),*refs.items()]:
  status('rendering',candidate=label)
  try:
   torch.manual_seed(42)
   state=model.get_state_for_audio_prompt(str(p))
   if label!='Ritsu_control':export_model_state(state,out/(label+'.safetensors'))
   torch.manual_seed(42)
   y=model.generate_audio(model_state=state,text_to_generate=receipt['text']).detach().cpu().float().numpy().reshape(-1)
   if not len(y) or not np.isfinite(y).all() or np.max(np.abs(y))>=2:raise RuntimeError('INVALID_SYNTHESIS')
   rawp=out/(label+'_raw.wav');write(rawp,y)
   z=norm(y);aud=out/(label+'_audition.wav');write(aud,z);all_audio.extend([z,np.zeros(24000,dtype=np.float32)])
   receipt['auditions'][label]={'rawSha256':digest(rawp),'auditionSha256':digest(aud),'rawStats':stats(y),'listeningStats':stats(z),'referenceSha256':digest(p)}
   if label!='Ritsu_control':receipt['auditions'][label]['stateSha256']=digest(out/(label+'.safetensors'))
  except Exception as e:receipt['auditions'][label]={'error':str(e)}
  save('receipt.json',receipt)
 if digest(source)!=src_hash or digest(control)!=approved:raise RuntimeError('SOURCE_CHANGED')
 if len(receipt['auditions'])!=5 or any('error' in v for v in receipt['auditions'].values()):raise RuntimeError('ONE_OR_MORE_AUDITIONS_FAILED')
 combined=out/'Drew-whisper-comparison.wav';write(combined,np.concatenate(all_audio))
 receipt['comparisonSha256']=digest(combined);receipt['order']=['Ritsu_control',*refs];save('receipt.json',receipt)
 status('rendered_not_delivered',comparison=str(combined),sha256=digest(combined))
try:run()
except Exception as e:
 status('blocked',error=str(e));(out/'traceback.txt').write_text(traceback.format_exc(),encoding='utf8');raise
'''
def ps(s):
 enc=base64.b64encode(s.encode('utf-16le')).decode()
 if len(enc)>6500:raise RuntimeError('SSH_COMMAND_BUDGET')
 p=subprocess.run(['cauldron','powershell.exe','-NoLogo','-NoProfile','-NonInteractive','-EncodedCommand',enc],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=180)
 print(p.stdout,flush=True)
 if p.returncode or 'DREW_RECOVERY_OK' not in p.stdout:raise RuntimeError('REMOTE_BLOCKED; inspect output')
def main():
 a=argparse.ArgumentParser();a.add_argument('verb',choices=['start','status','drop']);a.add_argument('--run',default='v1.0.0');a.add_argument('--peer',help='Exact Tailscale phone IP, required for drop');args=a.parse_args()
 if not re.fullmatch(r'[A-Za-z0-9_.-]{1,40}',args.run):raise ValueError('bad run id')
 pre="$ErrorActionPreference='Stop';$d=Join-Path $env:LOCALAPPDATA 'DrewWhisperRecovery\\"+args.run+"';$p=Join-Path $d 'worker.py';$task='DrewWhisperRecovery-"+args.run+"';"
 if args.verb=='status':
  ps(pre+"if(Test-Path (Join-Path $d 'status.json')){Get-Content (Join-Path $d 'status.json') -Raw};Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue|Select-Object TaskName,State|ConvertTo-Json -Compress;Write-Output 'DREW_RECOVERY_OK'");return
 if args.verb=='drop':
  if not args.peer or not re.fullmatch(r'100\.\d{1,3}\.\d{1,3}\.\d{1,3}',args.peer):raise ValueError('Supply exact phone tailnet IP')
  ps(pre+"$s=Get-Content (Join-Path $d 'status.json') -Raw|ConvertFrom-Json;if($s.phase -ne 'rendered_not_delivered'){throw 'NOT_RENDERED'};$f=Join-Path $d 'Drew-whisper-comparison.wav';if((Get-FileHash $f).Hash -ne $s.sha256){throw 'HASH_MISMATCH'};$ts=(Get-Command tailscale.exe).Source;$peers=(& $ts status --json|ConvertFrom-Json).Peer.PSObject.Properties.Value;$match=@($peers|Where-Object {$_.Online -and $_.TailscaleIPs -contains '"+args.peer+"' -and $_.OS -eq 'android'});if($match.Count -ne 1){throw 'ANDROID_PEER_NOT_VERIFIED'};& $ts file cp $f '"+args.peer+":';if($LASTEXITCODE -ne 0){throw 'TAILDROP_FAILED'};Write-Output 'DREW_RECOVERY_OK'");return
 data=WORKER.encode(); h=hashlib.sha256(data).hexdigest().upper(); b=base64.b64encode(data).decode()
 ps(pre+"if(Test-Path (Join-Path $d 'status.json')){throw 'RUN_ALREADY_EXISTS; use status or new run ID'};if(Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue){throw 'TASK_ALREADY_EXISTS'};New-Item -ItemType Directory -Force $d|Out-Null;Write-Output 'DREW_RECOVERY_OK'")
 for off in range(0,len(b),600):
  chunk=b[off:off+600]
  ps(pre+"$f=Join-Path $d 'worker.b64';$s=if(Test-Path $f){[IO.File]::ReadAllText($f)}else{''};$o="+str(off)+";$c='"+chunk+"';if($s.Length -eq $o){[IO.File]::AppendAllText($f,$c,[Text.Encoding]::ASCII)}elseif($s.Length -ge ($o+$c.Length) -and $s.Substring($o,$c.Length) -ceq $c){}else{throw 'STAGING_COLLISION'};Write-Output 'DREW_RECOVERY_OK'")
 ps(pre+"$b=[Convert]::FromBase64String([IO.File]::ReadAllText((Join-Path $d 'worker.b64')));[IO.File]::WriteAllBytes($p,$b);if((Get-FileHash $p).Hash -ne '"+h+"'){throw 'WORKER_SHA_MISMATCH'};$py=Join-Path $env:USERPROFILE 'Documents\\Codex\\Venice\\PocketTTS\\.venv\\Scripts\\python.exe';if(!(Test-Path $py)){throw 'EXISTING_POCKET_PYTHON_MISSING'};$act=New-ScheduledTaskAction -Execute $py -Argument ('\"'+$p+'\"') -WorkingDirectory $d;$principal=New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited;Register-ScheduledTask -TaskName $task -Action $act -Principal $principal|Out-Null;Start-ScheduledTask -TaskName $task;Write-Output 'DREW_RECOVERY_OK'")
 print('DISPATCH_REQUESTED_NOT_RENDERED; use status')
if __name__=='__main__':main()
