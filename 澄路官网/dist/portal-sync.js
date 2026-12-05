/* Bounded polling. Never replace an open dialog or a form with unsaved input. */
let portalSyncToken=null,portalSyncRunning=false;
function portalSyncStatus(message){let label=P.querySelector('[data-sync-status]');const bar=P.querySelector('.portal-topbar');if(!bar)return;if(!label){label=document.createElement('span');label.dataset.syncStatus='';label.className='panel-subtitle';label.setAttribute('role','status');bar.append(label)}label.textContent=message;}
document.addEventListener('input',e=>{const form=e.target.closest('form');if(form)form.dataset.syncDirty='1'});
function portalEditing(){return busy||M.open||!!document.querySelector('#cs-panel:not([hidden])')||!!P.querySelector('form[data-sync-dirty="1"]')||['INPUT','TEXTAREA','SELECT'].includes(document.activeElement?.tagName)}
async function syncPortal(){
 if(portalSyncRunning||document.hidden||!user){if(!user)portalSyncToken=null;return}
 portalSyncRunning=true;
 try{
  const value=await api('/api/sync');
  if(portalSyncToken!==value.revision){
   if(portalEditing()){portalSyncStatus('有新动态，结束编辑后自动同步');return}
   const x=window.scrollX,y=window.scrollY,main=P.querySelector('.portal-main'),scroll=main?.scrollTop;
   const applied=await refresh({canRender:()=>!portalEditing()});if(applied===false){portalSyncStatus('有新动态，结束编辑后自动同步');return}portalSyncToken=value.revision;window.scrollTo(x,y);if(scroll!=null&&P.querySelector('.portal-main'))P.querySelector('.portal-main').scrollTop=scroll;
  }
  portalSyncStatus('已同步 · 每 5 秒检查更新');
 }catch{portalSyncStatus('同步暂未完成，可点击刷新重试')}finally{portalSyncRunning=false}
}
setInterval(syncPortal,5000);window.addEventListener('focus',syncPortal);document.addEventListener('visibilitychange',()=>{if(!document.hidden)syncPortal()});

const renderWithContact=render;render=function(){renderWithContact();ChengluUI.applyContact(data.settings||{})};
