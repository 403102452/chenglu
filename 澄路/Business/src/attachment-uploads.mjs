import {randomUUID} from 'node:crypto';
import {Fault} from './service.mjs';
import {hash} from './store.mjs';
import {validateAttachmentMetadata} from './attachment-validation.mjs';

const CHUNK=65536,MAX=512000,TTL=86400000;
const need=(ok,message,status=400)=>{if(!ok)throw new Fault(status,message)};
const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const sha=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.test(v);
// Parts are immutable, owner-bound encrypted records. Completion and cancellation
// serialize with part writes in SQLite, so neither can resurrect a cancelled upload.
export class AttachmentUploads {
  constructor(business){this.b=business;this.s=business.s}
  partID(id,index){return `attachment-part:${id}:${index}`}
  get(u,id){need(uuid(id),'上传标识无效');const r=this.s.recordByID('attachment-upload',id);need(r,'上传记录不存在',404);this.b.owner(u,r);return r}
  clearParts(r){for(let i=0;i<Math.ceil(r.data.meta.size/CHUNK);i++)this.s.run('DELETE FROM records WHERE kind=? AND id=?','attachment-part',this.partID(r.id,i))}
  cleanup(u){this.s.transaction(()=>{for(const r of this.s.records('attachment-upload',u?.id)){if(r.data.state==='uploading'&&r.data.expiresAt<=this.b.now()){this.clearParts(r);this.s.record('attachment-upload',r.id,r.owner,{...r.data,state:'expired'})}}})}
  view(r){
    const d=r.data,received=[];
    if(d.state==='uploading')for(let i=0;i<Math.ceil(d.meta.size/CHUNK);i++){const p=this.s.recordByID('attachment-part',this.partID(r.id,i));if(p)received.push({index:i,sha256:p.data.sha256,size:p.data.size})}
    return {uploadId:r.id,state:d.state,chunkSize:CHUNK,expiresAt:d.expiresAt,received,...(d.result?{result:d.result}:{})};
  }
  begin(u,input){
    this.cleanup(u);let meta;try{meta=validateAttachmentMetadata(input)}catch(e){throw new Fault(400,e.message)}
    need(uuid(input.requestKey),'上传请求标识无效');need(Number.isInteger(input.size)&&input.size>0&&input.size<=MAX,'附件大小须在1到500KB之间');need(sha(input.sha256),'文件摘要无效');meta={...meta,size:input.size,sha256:input.sha256};
    const receipt=this.b.ticketMutation(u,'attachment-begin',input.requestKey,meta,()=>{
      need(this.s.records('attachment-upload',u.id).filter(x=>x.data.state==='uploading').length<20,'未完成上传过多，请先移除不用的附件',409);
      const uploadId=randomUUID();this.s.record('attachment-upload',uploadId,u.id,{meta,state:'uploading',expiresAt:this.b.now()+TTL});this.s.audit(u.id,'attachment.begin',uploadId);return {uploadId};
    });
    const r=this.get(u,receipt.uploadId);need(!['cancelled','expired'].includes(r.data.state),'上传已取消或过期，请移除此附件后重新选择',410);if(r.data.state==='complete')need(this.s.recordByID('attachment',r.data.result.id),'附件已移除或过期，请重新选择',410);return this.view(r);
  }
  status(u,input){this.cleanup(u);return this.view(this.get(u,input.uploadId))}
  chunk(u,input){
    this.cleanup(u);return this.s.transaction(()=>{
      const r=this.get(u,input.uploadId),d=r.data;need(d.state==='uploading','上传已完成、取消或过期',409);
      const index=input.index,count=Math.ceil(d.meta.size/CHUNK);need(Number.isInteger(index)&&index>=0&&index<count,'分片序号无效');
      const expected=Math.min(CHUNK,d.meta.size-index*CHUNK);need(typeof input.base64==='string'&&input.base64.length<=4*Math.ceil(CHUNK/3)&&/^[A-Za-z0-9+/]*={0,2}$/.test(input.base64),'分片编码无效');
      const bytes=Buffer.from(input.base64,'base64');need(bytes.length===expected&&bytes.toString('base64')===input.base64,'分片大小或编码无效');need(sha(input.sha256)&&hash(bytes)===input.sha256,'分片摘要不匹配');
      const pid=this.partID(r.id,index),previous=this.s.recordByID('attachment-part',pid);
      if(previous){need(previous.data.sha256===input.sha256,'同一分片内容已变化，请重新选择文件',409);return {index,sha256:input.sha256,duplicate:true}}
      this.s.record('attachment-part',pid,u.id,{uploadId:r.id,index,size:bytes.length,sha256:input.sha256,secret:this.s.encrypt(input.base64)});return {index,sha256:input.sha256};
    });
  }
  finish(u,input){
    this.cleanup(u);return this.s.transaction(()=>{
      const r=this.get(u,input.uploadId),d=r.data;
      if(d.state==='complete'){need(this.s.recordByID('attachment',d.result.id),'附件已移除或过期，请重新选择',410);return {...d.result,duplicate:true}}
      need(d.state==='uploading','上传已取消或过期',410);
      const parts=[];
      for(let i=0;i<Math.ceil(d.meta.size/CHUNK);i++){const p=this.s.recordByID('attachment-part',this.partID(r.id,i));need(p,'文件尚未传完，请继续上传',409);this.b.owner(u,p);parts.push(Buffer.from(this.s.decrypt(p.data.secret),'base64'))}
      const bytes=Buffer.concat(parts);need(bytes.length===d.meta.size&&hash(bytes)===d.meta.sha256,'完整文件摘要不匹配，请移除后重新选择',409);
      const result=this.b.attachment(u,{...d.meta,base64:bytes.toString('base64'),requestKey:r.id});
      this.clearParts(r);this.s.record('attachment-upload',r.id,u.id,{...d,state:'complete',result});this.s.audit(u.id,'attachment.finish',r.id);return result;
    });
  }
  cancel(u,input){
    return this.s.transaction(()=>{
      const r=this.get(u,input.uploadId);if(r.data.state==='cancelled')return {ok:true,duplicate:true};
      if(r.data.state==='complete')this.b.discardAttachment(u,r.data.result.id);
      this.clearParts(r);this.s.record('attachment-upload',r.id,u.id,{meta:r.data.meta,state:'cancelled',expiresAt:r.data.expiresAt});this.s.audit(u.id,'attachment.cancel',r.id);return {ok:true};
    });
  }
}
