import {createHmac} from 'node:crypto';

// RFC 6238 / RFC 4226. Seeds remain in the encrypted inventory, never in a response.
export function decodeBase32(value){
 if(typeof value!=='string'||value.length>128)throw new Error('Invalid TOTP seed');
 const compact=value.toUpperCase().replace(/ /g,''),raw=compact.replace(/=+$/,'');
 if(compact.includes('=')&&(compact.length%8!==0||compact.length-raw.length!==(8-raw.length%8)%8))throw new Error('Invalid TOTP padding');
 if(!/^[A-Z2-7]+$/.test(raw)||![0,2,4,5,7].includes(raw.length%8))throw new Error('Invalid TOTP seed');
 let bits=0,buffer=0;const out=[];
 for(const c of raw){buffer=(buffer<<5)|'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'.indexOf(c);bits+=5;if(bits>=8){bits-=8;out.push((buffer>>>bits)&255)}}
 if(bits&&(buffer&((1<<bits)-1)))throw new Error('Non-canonical TOTP seed');
 if(out.length<20||out.length>64)throw new Error('TOTP seed must contain 20–64 bytes');
 return Buffer.from(out);
}
export function totp(seed,now,{algorithm='sha1',digits=6,period=30}={}){
 if(!Number.isSafeInteger(now)||now<0||!['sha1','sha256','sha512'].includes(algorithm)||![6,8].includes(digits)||period!==30)throw new Error('Invalid TOTP parameters');
 const key=decodeBase32(seed),counter=Buffer.alloc(8),step=Math.floor(now/(period*1000));counter.writeBigUInt64BE(BigInt(step));
 const digest=createHmac(algorithm,key).update(counter).digest();key.fill(0);
 const offset=digest[digest.length-1]&15,number=digest.readUInt32BE(offset)&0x7fffffff;
 return {code:String(number%(10**digits)).padStart(digits,'0'),issuedAt:now,expiresAt:(step+1)*period*1000,period};
}
