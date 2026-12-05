"""Actual system curl through a disposable loopback CONNECT proxy; no TLS bypass."""
import json,socket,subprocess,threading
from pathlib import Path
root=Path(__file__).resolve().parents[1]
passed=[]
for direction,cancel in [(d,c) for d in ["--download","--upload"] for c in [False,True]]:
    with socket.socket() as listener:
        listener.bind(('127.0.0.1',0));listener.listen();listener.settimeout(5)
        port=listener.getsockname()[1];observed={}
        def proxy():
            try:
                with listener.accept()[0] as client:
                    client.settimeout(5);data=b''
                    while b'\r\n\r\n' not in data and len(data)<8192:
                        part=client.recv(1024)
                        if not part:break
                        data+=part
                    observed['request']=data.decode('ascii')
                    if cancel:observed['closed']=client.recv(1)==b''
                    else:client.sendall(b'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
            except Exception as e:observed['error']=str(e)
        thread=threading.Thread(target=proxy);thread.start()
        result=subprocess.run([str(root/'.build/speed-probe'),direction,str(port)]+(['--cancel'] if cancel else []),capture_output=True,text=True,timeout=8)
        thread.join(6)
        assert not thread.is_alive() and 'error' not in observed,observed
        assert observed['request'].startswith('CONNECT speed.cloudflare.com:443 HTTP/1.1'),observed
        if cancel:assert result.returncode==3 and observed.get('closed'),(result,observed)
        else:assert result.returncode==2 and 'status=0 ' not in result.stdout,result
        name='cancel closes the actual curl proxy socket' if cancel else 'proxy refusal fails the actual curl request without a successful sample'
        name=direction+' '+name;passed.append(name);print('PASS',name)
(root/'test-output/speed-integration.json').write_text(json.dumps({'passed':passed,'count':len(passed),'scope':'loopback CONNECT refusal/cancel; no real throughput or privileged network acceptance'},indent=2)+'\n')
print(f'{len(passed)} speed proxy integration checks passed')
