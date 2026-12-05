import {isIP} from 'node:net';
const sensitive=/(password|secret|token|authorization|订阅地址|subscription)/i;
export function redactDiagnostic(input){
  const scrub=value=>value.replace(/https?:\/\/[^\s"<>]+/gi,'[URL REDACTED]')
    .replace(/(?<![\w:])(?:[0-9a-f]{0,4}:){2,}[0-9a-f:.]*(?:%[\w.-]+)?/gi,ip=>isIP(ip.split('%')[0])===6?'[IPv6 REDACTED]':ip)
    .replace(/\b(?:\d{1,3}\.){3}\d{1,3}\b/g,'[IP REDACTED]');
  try {
    const walk=value=>Array.isArray(value)?value.map(walk):value&&typeof value==='object'?Object.fromEntries(Object.entries(value).map(([k,v])=>[k,sensitive.test(k)?'[REDACTED]':walk(v)])):typeof value==='string'?scrub(value):value;
    return JSON.stringify(walk(JSON.parse(input)),null,2);
  }catch{
    return scrub(input.replace(/(^|\n)([^\n]*(?:password|secret|token|authorization|订阅地址|subscription)\s*["']?\s*[:=])[^\n]*/gi,'$1$2 [REDACTED]'));
  }
}
