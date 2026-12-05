'use strict';
function bindAttachmentPreview({input,draft,discard,cancelUpload,onChange}){
  const host=document.createElement('section');host.className='attachment-preview';input.parentElement.after(host);
  const progress=document.createElement('p');progress.className='attachment-progress muted';progress.setAttribute('role','status');
  let revision=0;
  function draw(message=''){
    const current=++revision;host.replaceChildren();
    const note=document.createElement('p');note.className='muted';note.textContent='可多次选择添加，最多5个PNG、JPEG、UTF-8 TXT或JSON，每个不超过500KB。';host.append(note);
    const privacy=document.createElement('p');privacy.className='muted';privacy.textContent='截图中的邮箱、密钥和个人信息不会自动遮挡，请检查后再提交。TXT与JSON会在上传时脱敏。';host.append(privacy);
    progress.textContent=message;host.append(progress);
    for(const entry of draft.attachmentEntries){
      const row=document.createElement('div');row.className='attachment-item';host.append(row);
      const title=document.createElement('p');title.className='attachment-name';title.textContent=entry.name+(entry.size==null?'':` · ${Math.ceil(entry.size/1024)} KB`);row.append(title);
      const status=document.createElement('p');status.className='muted';status.textContent=entry.id&&!entry.needsFile?'已上传，提交时自动附上':entry.selected?'待提交':'需要重新选择同名文件，或移除此项';row.append(status);
      const remove=document.createElement('button');remove.type='button';remove.textContent='移除此附件';remove.setAttribute('aria-label','移除附件 '+entry.name);row.append(remove);
      remove.onclick=async()=>{
        const form=input.form,controls=[...form.querySelectorAll('input,textarea,select,button')].map(el=>[el,el.disabled]);
        for(const [el] of controls)el.disabled=true;
        const dialog=form.closest('dialog'),prevent=e=>e.preventDefault();dialog?.addEventListener('cancel',prevent);
        try{await draft.removeAttachmentAt(entry.localId,discard,cancelUpload);draw('已移除 '+entry.name+'，文字已保留。');onChange()}
        catch(e){progress.textContent=e.message}
        finally{for(const [el,disabled] of controls)el.disabled=disabled;dialog?.removeEventListener('cancel',prevent);input.focus()}
      };
      const file=draft.attachmentFile(entry.localId);
      if(file&&['image/png','image/jpeg'].includes(file.type)){
        const reader=new FileReader();reader.onload=()=>{
          if(current!==revision||!host.isConnected)return;
          const img=document.createElement('img');img.alt='待上传截图：'+entry.name;img.className='attachment-thumbnail';img.src=reader.result;
          img.onerror=()=>{if(current===revision){img.remove();status.textContent='无法预览这张图片，请移除后重新导出PNG或JPEG。'}};row.append(img);
        };reader.onerror=()=>{if(current===revision)status.textContent='文件读取失败，请移除后重新选择。'};reader.readAsDataURL(file);
      }
    }
  }
  input.addEventListener('change',()=>{
    try{draft.selectFiles(input.files);input.value='';draw();const error=input.form?.querySelector('.error');if(error)error.textContent='';onChange()}
    catch(e){input.value='';draw(e.message)}
  });
  draw();return host;
}
