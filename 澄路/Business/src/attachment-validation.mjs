import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {redactDiagnostic} from './redaction.mjs';

const worker=fileURLToPath(new URL('./image-validation-worker.mjs',import.meta.url));
const extensions={'image/png':/\.png$/i,'image/jpeg':/\.jpe?g$/i,'text/plain':/\.txt$/i,'application/json':/\.json$/i};

// Decode untrusted images outside the business process, with bounded work and output.
// This verifies image data; it does not inspect or redact text visible in screenshots.
export function validateAttachmentMetadata({name,mime}){
  if(typeof name!=='string'||!name.trim()||name.length>120||/[\\/\x00-\x1f\x7f]/.test(name))throw Error('文件名不正确');
  name=name.trim();
  if(!Object.hasOwn(extensions,mime))throw Error('仅接受PNG、JPEG、TXT或JSON');
  if(!extensions[mime].test(name))throw Error('文件扩展名与类型不一致');
  return {name,mime};
}

export function validateAttachment(input){
  const {name,mime}=validateAttachmentMetadata(input),{base64}=input;
  if(typeof base64!=='string'||!base64.length||base64.length>682668||base64.length%4||!/^[A-Za-z0-9+/]*={0,2}$/.test(base64))throw Error('附件过大或编码无效');
  const data=Buffer.from(base64,'base64');
  if(data.toString('base64')!==base64)throw Error('附件编码无效');
  if(!data.length||data.length>512000)throw Error('附件大小须小于500KB');
  if(mime.startsWith('image/')){
    const result=spawnSync(process.execPath,['--max-old-space-size=128',worker,mime],{
      input:data,timeout:5000,maxBuffer:4096,env:{...process.env,NODE_OPTIONS:''},windowsHide:true,
    });
    if(result.error?.code==='ETIMEDOUT')throw Error('图片校验超时，请缩小图片后重试');
    if(result.error||result.status!==0)throw Error('图片损坏、格式不支持或像素过大，请重新导出PNG或JPEG（最多1200万像素）');
    let image;try{image=JSON.parse(result.stdout.toString('utf8'))}catch{throw Error('图片校验未完成，请重试')}
    if(!Number.isInteger(image.width)||!Number.isInteger(image.height)||image.width<1||image.height<1||image.width*image.height>12000000)throw Error('图片校验未完成，请重试');
    return {name,mime,data,cleaned:data,image};
  }
  let value;try{value=new TextDecoder('utf-8',{fatal:true}).decode(data)}catch{throw Error('文本附件必须使用UTF-8编码')}
  if(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/.test(value))throw Error('文本附件包含无效控制字符');
  if(mime==='application/json'){try{JSON.parse(value)}catch{throw Error('JSON附件格式不正确')}}
  const cleaned=Buffer.from(redactDiagnostic(value));
  return {name,mime,data,cleaned};
}
