// Drop all arbitrary upstream text, addresses, URLs and credentials. These
// display-only observations never grant access, switch exits or trigger refunds.
export const diagnosticStates=['http-response','http-denied','http-error','dns-failed','connect-failed','tls-failed','http-failed','timeout','upstream-unavailable'];
export const entryExitStates=['same-host','upstream-connected','upstream-connect-failed','upstream-tls-failed','upstream-denied','upstream-timeout'];
export function networkDiagnostics(raw,now){
  const fresh=x=>Number.isSafeInteger(x)&&x>0&&x<=now&&now-x<90000;
  const entry=raw?.clientEntry,exit=raw?.entryExit,target=raw?.exitTarget;
  const unknown=()=>({state:'unknown',measuredAt:null});
  const result={clientEntry:unknown(),entryExit:unknown(),exitTarget:unknown()};
  if(entry?.state==='observed'&&fresh(entry.measuredAt))result.clientEntry={state:'observed',measuredAt:entry.measuredAt};
  if(entryExitStates.includes(exit?.state)&&fresh(exit.measuredAt))result.entryExit={state:exit.state,measuredAt:exit.measuredAt};
  if(diagnosticStates.includes(target?.state)&&fresh(target.measuredAt)){
    const http=target.state.startsWith('http-')&&target.state!=='http-failed',code=target.httpStatus;
    const matching=!http||(Number.isSafeInteger(code)&&code>=100&&code<=599&&(target.state==='http-denied'?[401,403,429].includes(code):target.state==='http-response'?code>=200&&code<400:!(code>=200&&code<400)&&![401,403,429].includes(code)));
    if(matching)result.exitTarget={state:target.state,measuredAt:target.measuredAt,...(http?{httpStatus:code}:{})};
  }
  return result;
}
