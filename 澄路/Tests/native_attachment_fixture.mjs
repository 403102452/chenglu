// Disposable native WKWebView fixture. It creates no network listener or system service.
import {mkdtempSync,writeFileSync,mkdirSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {Store} from '../Business/src/store.mjs';
import {Business} from '../Business/src/service.mjs';
import png from '../Business/src/vendor/pngjs-7.0.0/lib/png.js';
const home=mkdtempSync(join(tmpdir(),'chenglu-native-multi-'));
const store=new Store(join(home,'business')),business=new Business(store);
const email='multi-attachment@example.test',password='Native-multi-fixture-only-2026';
const user=business.createUser({email,password});business.accept(user,{version:business.agreement,accepted:true});store.close();
writeFileSync(join(home,'preferences.json'),JSON.stringify({systemProxy:true,allowLAN:true,notifications:false,mixedPort:19890,controllerPort:19891,appearance:'system',onboardingDismissed:true}),{mode:0o600});
const files=join(home,'samples');mkdirSync(files,{mode:0o700});
const bitmap=new png.PNG({width:64,height:64});bitmap.data.fill(180);writeFileSync(join(files,'image.png'),png.PNG.sync.write(bitmap));
writeFileSync(join(files,'report.txt'),'Native multi-file test report.');
writeFileSync(join(files,'diagnostic.json'),JSON.stringify({note:'Synthetic diagnostic',token:'fixture-private-token'}));
writeFileSync('test-output/native-multi-fixture.json',JSON.stringify({home,files,email,password},null,2),{mode:0o600});
console.log(JSON.stringify({home,files}));
