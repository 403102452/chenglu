'use strict';
function createAttachmentUploader({request,crypto:cryptoAPI=crypto}={}){
  const digest=async bytes=>Array.from(new Uint8Array(await cryptoAPI.subtle.digest('SHA-256',bytes))).map(b=>b.toString(16).padStart(2,'0')).join('');
  const stopped=signal=>{if(signal?.aborted)throw Error('上传已暂停。草稿和已收分片保留，重新提交可继续；移除附件会清理上传。')};
  const encode=bytes=>{let binary='';for(const byte of bytes)binary+=String.fromCharCode(byte);return btoa(binary)};
  const upload=async(file,requestKey,{signal,onState=()=>{}}={})=>{
    stopped(signal);if(!file||!Number.isInteger(file.size)||file.size<1||file.size>512000)throw Error('附件大小须在1到500KB之间');
    const bytes=new Uint8Array(await file.arrayBuffer());if(bytes.length!==file.size)throw Error('文件大小已变化，请重新选择');
    const sha256=await digest(bytes),mime=file.type||(file.name.toLowerCase().endsWith('.json')?'application/json':'text/plain');stopped(signal);
    const call=(path,data)=>request('/attachments/'+path,data,{signal});
    const state=await call('begin',{name:file.name,mime,size:bytes.length,sha256,requestKey});
    if(!/^[0-9a-f-]{36}$/i.test(state.uploadId)||state.chunkSize!==65536||!['uploading','complete'].includes(state.state)||!Array.isArray(state.received))throw Error('上传状态回执无效');
    onState({uploadId:state.uploadId,bytes:0,total:bytes.length});stopped(signal);
    if(state.state!=='complete'){
      let receivedBytes=0;
      for(let offset=0,index=0;offset<bytes.length;offset+=state.chunkSize,index++){
        stopped(signal);const part=bytes.subarray(offset,Math.min(offset+state.chunkSize,bytes.length)),sha256=await digest(part);
        const previous=state.received.find(p=>p.index===index);
        if(previous){if(previous.sha256!==sha256||previous.size!==part.length)throw Error('服务器分片与当前文件不一致，请移除后重选')}
        else{const receipt=await call('chunk',{uploadId:state.uploadId,index,sha256,base64:encode(part)});if(receipt.index!==index||receipt.sha256!==sha256)throw Error('分片回执无效，请保持内容重试')}
        receivedBytes+=part.length;onState({uploadId:state.uploadId,bytes:receivedBytes,total:bytes.length});
      }
    }
    stopped(signal);const result=await call('finish',{uploadId:state.uploadId});return [result.id];
  };
  upload.cancel=uploadId=>request('/attachments/cancel',{uploadId});return upload;
}
if(typeof module!=='undefined')module.exports={createAttachmentUploader};
