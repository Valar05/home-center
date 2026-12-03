'use strict';
const {createHash,createHmac,timingSafeEqual}=require('node:crypto');
const {canonical,envelope}=require('./creator_mutations');
const publication=require('./creator_publication');
const hash=x=>createHash('sha256').update(x).digest('hex');
const fail=(code,status=400)=>Object.assign(new Error(code),{code,status});
const ops={'creator.schedule.create':'Approve a durable Instagram publication schedule','creator.schedule.cancel':'Cancel a pending schedule','creator.schedule.status':'Read an owned schedule','creator.schedule.list':'List owned schedules'};
const entries=()=>Object.fromEntries(Object.entries(ops).map(([k,summary])=>[k,{summary,write:k.endsWith('.create')||k.endsWith('.cancel'),requiresRequestId:!k.endsWith('.list'),requiredScopes:[],input:{requestId:'stable schedule ID',payload:'exact signed schedule or cancellation payload',approval:'owner HMAC'}}]));
const ownerOf=user=>{const email=String(user?.email||'').trim().toLowerCase();if(!email.includes('@'))throw fail('IDENTITY_REQUIRED',403);return hash(email);};
const validId=x=>typeof x==='string'&&/^[A-Za-z0-9_-]{16,100}$/.test(x);
function auth(owner,operation,args,key,now=Date.now()){
 const {requestId,payload,approval}=args;
 if(!validId(requestId)||!payload||!approval||!Number.isSafeInteger(approval.expiresAt)||approval.expiresAt<=now||approval.expiresAt>now+900000||!/^[a-f0-9]{64}$/.test(key||'')||!/^[a-f0-9]{64}$/.test(approval.signature||''))throw fail('APPROVAL_REQUIRED',403);
 const body=envelope(owner,operation,requestId,payload,approval.expiresAt);if(Buffer.byteLength(body)>16000||!timingSafeEqual(createHmac('sha256',Buffer.from(key,'hex')).update(body).digest(),Buffer.from(approval.signature,'hex')))throw fail('APPROVAL_MISMATCH',403);
 return hash(canonical({owner,operation,payload}));
}
function validate(p,now=Date.now()){
 if(!p||Object.keys(p).some(k=>!['publishAt','publication','accountId'].includes(k))||typeof p.publishAt!=='string'||!/(Z|[+-]\d\d:\d\d)$/.test(p.publishAt)||!Number.isFinite(Date.parse(p.publishAt))||Date.parse(p.publishAt)<now+15*60000||Date.parse(p.publishAt)>now+90*86400000||p.publication?.accountId!==p.accountId)throw fail('SCHEDULE_INVALID');
 publication.validate('creator.instagram.container.create',p.publication);
}
const view=r=>({requestId:r.requestId,state:r.state,publishAt:r.publishAt,accountId:r.accountId,providerId:r.providerId||null,errorCode:r.errorCode||null});
async function run({admin,user,operation,args={},loadConfig}){
 const owner=ownerOf(user),db=admin.firestore(),col=db.collection('creatorSchedules');
 if(operation.endsWith('.list')){const q=await col.where('owner','==',owner).limit(100).get();return {schedules:q.docs.map(d=>view(d.data())),bounded:100};}
 if(!validId(args.requestId))throw fail('REQUEST_ID_INVALID');const ref=col.doc(hash(owner+':'+args.requestId));
 if(operation.endsWith('.status')){const s=await ref.get();if(!s.exists)throw fail('NOT_FOUND',404);return view(s.data());}
 const c=await loadConfig(owner,'instagram');const digest=auth(owner,operation,args,c.approvalKey);
 if(operation.endsWith('.create')){validate(args.payload);if(args.payload.accountId!==c.accountId)throw fail('ACCOUNT_MISMATCH',403);
 return db.runTransaction(async tx=>{const old=await tx.get(ref);if(old.exists){if(old.data().digest!==digest)throw fail('IDEMPOTENCY_CONFLICT',409);return view(old.data());}const r={owner,email:String(user.email).trim().toLowerCase(),requestId:args.requestId,digest,accountId:c.accountId,publishAt:args.payload.publishAt,dueMs:Date.parse(args.payload.publishAt)-10*60000,publication:args.payload.publication,state:'pending'};tx.create(ref,r);return view(r);});}
 if(operation.endsWith('.cancel')){if(Object.keys(args.payload).length!==1||args.payload.accountId!==c.accountId)throw fail('CANCEL_INVALID');return db.runTransaction(async tx=>{const old=await tx.get(ref);if(!old.exists||old.data().accountId!==c.accountId)throw fail('NOT_FOUND',404);const r=old.data();if(!['pending','processing','cancelled'].includes(r.state))throw fail('CANCEL_TOO_LATE',409);tx.update(ref,{state:'cancelled',dueMs:253402300799999});return view({...r,state:'cancelled'});});}throw fail('OPERATION_INVALID');
}
function signed(owner,operation,requestId,payload,key){const expiresAt=Date.now()+600000;return {requestId,payload,approval:{expiresAt,signature:createHmac('sha256',Buffer.from(key,'hex')).update(envelope(owner,operation,requestId,payload,expiresAt)).digest('hex')}};}
async function tick({admin,google,loadConfig,session,now=Date.now()}){
 const db=admin.firestore();const due=await db.collection('creatorSchedules').where('dueMs','<=',now).orderBy('dueMs').limit(10).get();
 for(const doc of due.docs){const ref=doc.ref;let r;try{
 r=await db.runTransaction(async tx=>{const s=(await tx.get(ref)).data();if(!['pending','processing'].includes(s.state))return null;if(now>Date.parse(s.publishAt)+5*60000){tx.update(ref,{state:'held_overdue',dueMs:253402300799999});return null;}if(s.leaseUntil>now)return null;tx.update(ref,{leaseUntil:now+300000});return s;});if(!r)continue;
 const c=await loadConfig(r.owner,'instagram');if(c.accountId!==r.accountId)throw fail('ACCOUNT_MISMATCH');
 const createId=hash(r.owner+':'+r.requestId+':create'),publishId=hash(r.owner+':'+r.requestId+':publish');
 const invoke=(operation,id,payload)=>publication.run({admin,google,user:{email:r.email},operation,args:signed(r.owner,operation,id,payload,c.approvalKey),session,loadConfig});
 const created=await invoke('creator.instagram.container.create',createId,r.publication);
 if(created.status!=='container_created')throw fail('CREATE_NEEDS_RECONCILIATION');
 const live=await publication.run({admin,google,user:{email:r.email},operation:'creator.publication.status',args:{requestId:createId},session,loadConfig});
 if(live.live?.status_code==='ERROR'||live.live?.status_code==='EXPIRED')throw fail('CONTAINER_FAILED');
 if(now<Date.parse(r.publishAt)||live.live?.status_code!=='FINISHED'){await db.runTransaction(async tx=>{const x=(await tx.get(ref)).data();if(x.state==='cancelled'){tx.update(ref,{dueMs:253402300799999,leaseUntil:0});return;}tx.update(ref,{state:'processing',dueMs:now+60000,leaseUntil:0});});continue;}
 const claim=await db.runTransaction(async tx=>{const x=(await tx.get(ref)).data();if(x.state==='cancelled'){tx.update(ref,{dueMs:253402300799999,leaseUntil:0});return false;}tx.update(ref,{state:'publishing',dueMs:253402300799999});return true;});if(!claim)continue;
 const done=await invoke('creator.instagram.container.publish',publishId,{accountId:r.accountId,containerRequestId:createId});await ref.update({state:done.providerReadbackVerified?'verified':'needs_reconciliation',providerId:done.providerId||null,leaseUntil:0});
 }catch(e){if(r)await ref.update({state:'needs_reconciliation',dueMs:253402300799999,leaseUntil:0,errorCode:String(e.code||'UNKNOWN').replace(/[^A-Z0-9_]/g,'').slice(0,100)}).catch(()=>{});}}
}
module.exports={entries,run,tick,validate,auth,signed};
