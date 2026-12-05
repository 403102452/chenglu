'use strict';
// Drafts live only in the current window's session storage, never in shared localStorage.
function createTicketDrafts({storage,uuid=()=>crypto.randomUUID(),now=Date.now}={}){
  const prefix='chenglu-ticket-draft:',memory=new Map();
  const validKey=v=>typeof v==='string'&&/^[0-9a-f-]{36}$/i.test(v);
  function open(owner,scope){
    if(!validKey(owner)||!/^new$|^reply:[0-9a-f-]{36}$/i.test(scope))throw Error('草稿账户或工单标识无效');
    const key=prefix+owner+':'+scope;
    let state=memory.get(key),persistent=true;
    if(!state){try{const raw=storage.getItem(key);if(raw&&raw.length<=24000){const parsed=JSON.parse(raw);if(parsed.version===1&&validKey(parsed.requestKey)&&parsed.updated<=now()+60000&&parsed.updated>now()-86400000&&parsed.values&&typeof parsed.values==='object')state=parsed}}catch{persistent=false}}
    if(!state)state={version:1,requestKey:uuid(),updated:now(),values:{}};
    memory.set(key,state);
    function persist(){state.updated=now();memory.set(key,state);try{storage.setItem(key,JSON.stringify(state));persistent=true}catch{persistent=false}}
    const localFiles=new Map();
    function batch(){
      if(!state.files){
        state.files=[];
        if(state.fileName||state.attachment)state.files.push({localId:uuid(),name:state.attachment?.name||state.fileName,digest:state.fileDigest,key:state.fileKey,id:state.attachment?.id,needsFile:state.needsFile});
      }
      return state.files;
    }
    const draft={
      // File bytes remain in memory; only metadata and confirmed receipts enter session storage.
      get attachmentEntries(){return batch().map(item=>({...item,selected:localFiles.has(item.localId)}))},
      selectFiles(files){
        const incoming=Array.from(files||[]);if(!incoming.length)return;
        for(const f of incoming)if(f.size>512000)throw Error(`${f.name} 超过500KB，请缩小或移除后重试。`);
        const next=batch().map(x=>({...x})),pending=[];
        for(const f of incoming){
          let item=next.find(x=>x.name===f.name&&(x.size==null||x.size===f.size)&&!localFiles.has(x.localId)&&!pending.some(y=>y[0]===x.localId));
          if(!item){item={localId:uuid(),name:f.name,size:f.size};next.push(item)}
          item.size=f.size;item.needsFile=true;pending.push([item.localId,f]);
        }
        if(next.length>5)throw Error('每次最多5个附件，请先移除不用的文件。');
        state.files=next;for(const [id,file] of pending)localFiles.set(id,file);persist();
      },
      async removeAttachmentAt(localId,discard,cancelUpload){
        const item=batch().find(x=>x.localId===localId);if(!item)return;
        if(item.uploadId){if(!cancelUpload)throw Error('上传清理暂不可用，请稍后重试');await cancelUpload(item.uploadId)}else if(item.id)await discard(item.id);
        state.files=batch().filter(x=>x.localId!==localId);localFiles.delete(localId);persist();
      },
      async discardAll(discard,cancelUpload){for(const item of [...batch()])await draft.removeAttachmentAt(item.localId,discard,cancelUpload);draft.clear()},
      attachmentFile(localId){return localFiles.get(localId)},
      async attachments(upload,fingerprint,onProgress=()=>{}){
        const items=batch();const result=[];
        for(let index=0;index<items.length;index++){
          const item=items[index],file=localFiles.get(item.localId);
          onProgress({index:index+1,total:items.length,name:item.name,done:false});
          if(!file){if(item.id&&!item.needsFile){result.push(item.id);continue}throw Error(`请重新选择附件“${item.name}”，或移除它；文字和已上传附件会保留。`)}
          const digest=await fingerprint(file);
          if(item.digest!==digest){if(item.uploadId){if(!upload.cancel)throw Error('无法清理旧上传，请移除后重试');await upload.cancel(item.uploadId);delete item.uploadId}item.digest=digest;item.key=uuid();delete item.id;persist()}
          if(!item.id){
            let receipt;try{receipt=await upload(file,item.key,progress=>{if(progress.uploadId){item.uploadId=progress.uploadId;persist()}onProgress({index:index+1,total:items.length,name:item.name,done:false,bytes:progress.bytes,fileSize:progress.total})})}catch(error){throw Error(`附件“${item.name}”上传未完成：${error.message}`)}
            if(!Array.isArray(receipt)||!validKey(receipt[0]))throw Error('附件上传回执无效，请保持内容重试。');
            item.id=receipt[0];
          }
          item.needsFile=false;persist();result.push(item.id);
          onProgress({index:index+1,total:items.length,name:item.name,done:true});
        }
        return result;
      },

      get values(){return {...state.values}},get requestKey(){return state.requestKey},
      get attachmentID(){return state.attachment?.id||null},
      removeAttachment(){for(const field of ['fileName','fileDigest','fileKey','attachment','needsFile'])delete state[field];persist()},
      get note(){if(state.files)return '草稿仅保存在当前窗口，退出账户后清除。'+(state.files.length?`${state.files.length}个附件；已上传${state.files.filter(x=>x.id&&!x.needsFile).length}个，其余待上传（重新打开后需重选）。`:'')+(persistent?'':' 当前窗口存储不可用，刷新会丢失草稿。');return '草稿仅保存在当前窗口，退出账户后清除。'+(state.attachment?'已上传附件：'+state.attachment.name:state.fileName?'附件需要重新选择：'+state.fileName:'')+(persistent?'':' 当前窗口存储不可用，刷新会丢失草稿。')},
      capture(values){state.values={};for(const [name,max] of [['category',80],['title',120],['body',10000]])if(typeof values[name]==='string')state.values[name]=values[name].slice(0,max);persist()},
      selectFile(file){if(file){state.fileName=file.name;state.needsFile=true;persist()}},
      async attachment(file,upload,fingerprint){
        if(!file){if(state.needsFile)throw Error('请重新选择草稿中的附件，或清除草稿后重新填写。');if(state.attachment)return [state.attachment.id];if(state.fileName)throw Error('请重新选择草稿中的附件，或清除草稿后重新填写。');return []}
        if(file.size>512000)throw Error('附件须小于500KB，草稿已保留。');
        const digest=await fingerprint(file);
        if(state.fileDigest!==digest){state.fileDigest=digest;state.fileKey=uuid();state.fileName=file.name;delete state.attachment;persist()}
        if(state.attachment){state.needsFile=false;persist();return [state.attachment.id]}
        const result=await upload(file,state.fileKey);
        if(!Array.isArray(result)||!validKey(result[0]))throw Error('附件上传回执无效，草稿已保留。');
        state.attachment={id:result[0],name:file.name};state.needsFile=false;persist();return result;
      },
      clear(){memory.delete(key);try{storage.removeItem(key)}catch{}},
    };
    return draft;
  }
  function clear(){memory.clear();try{for(let n=storage.length-1;n>=0;n--){const key=storage.key(n);if(key?.startsWith(prefix))storage.removeItem(key)}}catch{}}
  return {open,clear};
}
function createTicketTransport({request,timeoutMs=30000}){
  return async(path,body,{signal}={})=>{
    const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),timeoutMs);
    const abort=()=>controller.abort();if(signal?.aborted)abort();else signal?.addEventListener('abort',abort,{once:true});
    try{return await request(path,body,{signal:controller.signal})}
    catch(error){if(signal?.aborted)throw Error('上传已暂停，草稿与已收分片保留，可重新提交继续。');if(controller.signal.aborted||error?.name==='TypeError')throw Error('网络请求未完成，草稿已保留。提交可能已成功，请保持原内容重试或刷新工单核对。');throw error}
    finally{clearTimeout(timer);signal?.removeEventListener('abort',abort)}
  };
}
if(typeof module!=='undefined')module.exports={createTicketDrafts,createTicketTransport};
