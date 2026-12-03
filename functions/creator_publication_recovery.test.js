'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),m=require('./creator_publication');
test('resume only confirmed bytes',()=>{assert.equal(m.nextOffset(null,100),0);assert.equal(m.nextOffset('bytes=0-49',100),50);for(const r of ['bytes=1-49','bytes=0-99','garbage'])assert.throws(()=>m.nextOffset(r,100));});
const a={artifactId:'fixture',sha256:'a'.repeat(64),bytes:123,format:'IMAGE'};
test('carousel validates each bound asset',()=>{const p={accountId:'123',format:'CAROUSEL',caption:'test',assets:[a,{...a,format:'VIDEO'}]};m.validate('creator.instagram.container.create',p);assert.throws(()=>m.validate('creator.instagram.container.create',{...p,assets:[a]}));assert.throws(()=>m.validate('creator.instagram.container.create',{...p,assets:[a,{...a,url:'https://evil.test'}]}));});
test('story payload selects media field',()=>{assert.deepEqual(m.instagramBody({format:'STORY_VIDEO'},'signed'),{media_type:'STORIES',video_url:'signed'});assert.deepEqual(m.instagramBody({format:'STORY_IMAGE'},'signed'),{media_type:'STORIES',image_url:'signed'});});
