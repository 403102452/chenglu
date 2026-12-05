"""Display-only projection: retain no arbitrary controller strings or payloads."""
STATES = ('http-response','http-denied','http-error','dns-failed','connect-failed','tls-failed','http-failed','timeout','upstream-unavailable')
ENTRY_EXIT_STATES = ('same-host','upstream-connected','upstream-connect-failed','upstream-tls-failed','upstream-denied','upstream-timeout')

def project(raw, now):
    raw = raw if isinstance(raw, dict) else {}
    result = {k: {'state':'unknown','measuredAt':None} for k in ('clientEntry','entryExit','exitTarget')}
    def fresh(v):
        return type(v) is int and v > 0 and 0 <= now-v < 90000
    for key, states in (('clientEntry',('observed',)),('entryExit',ENTRY_EXIT_STATES)):
        v=raw.get(key)
        if isinstance(v,dict) and v.get('state') in states and fresh(v.get('measuredAt')):
            result[key]={'state':v['state'],'measuredAt':v['measuredAt']}
    v=raw.get('exitTarget')
    if not isinstance(v,dict) or v.get('state') not in STATES or not fresh(v.get('measuredAt')):
        return result
    state=v['state'];code=v.get('httpStatus');http=state in ('http-response','http-denied','http-error')
    if http:
        if type(code) is not int or not 100<=code<=599:return result
        if state=='http-denied' and code not in (401,403,429):return result
        if state=='http-response' and not 200<=code<400:return result
        if state=='http-error' and (200<=code<400 or code in (401,403,429)):return result
    result['exitTarget']={'state':state,'measuredAt':v['measuredAt']} | ({'httpStatus':code} if http else {})
    return result
