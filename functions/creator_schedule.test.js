'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),s=require('./creator_schedule');
const p={accountId:'123',artifactId:'asset',sha256:'a'.repeat(64),bytes:'123',format:'IMAGE',caption:'fixture'};
test('schedule binds exact artifact and future time',()=>{const now=Date.now(),x={accountId:'123',publishAt:new Date(now+3600000).toISOString(),publication:p};s.validate(x,now);assert.throws(()=>s.validate({...x,accountId:'456'},now));assert.throws(()=>s.validate({...x,publishAt:new Date(now-1).toISOString()},now));});
test('schedule approval binds operation and payload',()=>{const owner='a'.repeat(64),key='b'.repeat(64),id='a'.repeat(32),op='creator.schedule.create',payload={accountId:'123'};const a=s.signed(owner,op,id,payload,key);assert.equal(s.auth(owner,op,a,key).length,64);assert.throws(()=>s.auth(owner,op,{...a,payload:{accountId:'456'}},key));assert.throws(()=>s.auth(owner,'creator.schedule.cancel',a,key));});
