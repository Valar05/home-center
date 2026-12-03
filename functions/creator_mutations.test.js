'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),{createHmac}=require('node:crypto');
const m=require('./creator_mutations');
const owner='a'.repeat(64),key='b'.repeat(64),operation='creator.youtube.schedule',requestId='test_request_123456',payload={videoId:'abcdefghijk',publishAt:'2099-01-01T00:00:00Z'},now=1000,expiresAt=2000;
const approval={expiresAt,signature:createHmac('sha256',Buffer.from(key,'hex')).update(m.envelope(owner,operation,requestId,payload,expiresAt)).digest('hex')};
test('approval bound to exact payload and request',()=>{assert.match(m.authorize({owner,operation,requestId,payload,approval,key,now}),/^[a-f0-9]{64}$/);assert.throws(()=>m.authorize({owner,operation,requestId,payload:{...payload,publishAt:'2099-02-01T00:00:00Z'},approval,key,now}),/MISMATCH/);assert.throws(()=>m.authorize({owner,operation,requestId,payload,approval,key,now:3000}),/REQUIRED/);});
test('schedule only private owned video, preserve status',async()=>{const c={accountId:'owner'},fetcher=async()=>new Response(JSON.stringify({items:[{id:payload.videoId,snippet:{channelId:'owner'},status:{privacyStatus:'private',embeddable:false}}]}));const a=await m.prepare({operation,p:payload,c,token:'fixture',fetcher});assert.equal(a.body.status.embeddable,false);assert.equal(a.body.status.publishAt,'2099-01-01T00:00:00.000Z');await assert.rejects(m.prepare({operation,p:payload,c:{accountId:'other'},token:'fixture',fetcher}),/NOT_OWNED/);});
test('arbitrary mutation unsupported',()=>assert.equal(m.entries()['creator.youtube.delete'],undefined));
