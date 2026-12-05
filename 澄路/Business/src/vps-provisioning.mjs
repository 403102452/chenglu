import {randomBytes} from 'node:crypto';
import {Fault} from './service.mjs';
import {publicIPv4} from './reputation.mjs';
const need=(ok,message,status=400)=>{if(!ok)throw new Fault(status,message)};
// Generates deployment material for a server owned by the operator. No SSH,
// purchasing, firewall changes, or remote installation happens on this host.
export class VPSProvisioning {
 constructor(b){this.b=b;this.s=b.s}
 list(admin){this.b.admin(admin);return this.s.records('vps-plan').map(r=>{const {secret,...d}=r.data;return {id:r.id,...d}})}
 create(admin,input){
  this.b.admin(admin);need(input.confirmOwned===true&&input.testOnly===true,'请确认服务器归你管理，当前仅生成部署资料');
  need(publicIPv4(input.ip),'需要服务器固定公网 IPv4');need(Number.isInteger(input.port)&&input.port>=1024&&input.port<=65535,'服务端口须为1024–65535');
  const password=randomBytes(32).toString('base64'),method='2022-blake3-aes-256-gcm';
  const provider={proxies:[{name:'VPS IPv4',type:'ss',server:input.ip,port:input.port,cipher:method,password,udp:true}]};
  return this.s.transaction(()=>{
   // This legacy exporter installs one fixed systemd service/config per host.
   // Shared-IP inventory is supported elsewhere, but generating a second
   // installation here would conflict with that service instead of adding users.
   need(!this.s.records('vps-plan').some(r=>r.data.ip===input.ip),'该服务器已有库存部署计划；请使用原计划，不能重复安装单实例服务',409);
   const stock=this.b.managedExits.save(admin,{name:input.name,expectedIPv4:input.ip,provider,testOnly:true});
   const server={server:'0.0.0.0',server_port:input.port,password,method,mode:'tcp_and_udp',timeout:300,ipv6_first:false,dns:'1.1.1.1'};
   const data={stockId:stock.id,generation:stock.generation,name:stock.name,ip:input.ip,port:input.port,protocol:'Shadowsocks 2022',state:'awaiting-server-install',createdAt:this.b.now(),remoteInstalled:false,secret:this.s.encrypt({server})};
   const planId='vps-'+stock.id;this.s.record('vps-plan',planId,null,data);this.s.audit(admin.id,'vps.plan.create',stock.id,{ip:input.ip,port:input.port});const {secret,...safe}=data;return {id:planId,...safe};
  });
 }
 export(admin,input){
  this.b.admin(admin);this.b.reauthenticate(admin,input.password);const r=this.s.recordByID('vps-plan',input.id);need(r,'部署计划不存在',404);
  const stock=this.b.managedExits.stock(r.data.stockId);need(stock.data.generation===r.data.generation&&stock.data.state!=='quarantine','库存已更换或撤销，旧部署材料不可再次导出',409);
  const {server}=this.s.decrypt(r.data.secret);
  const service='[Unit]\nDescription=Chenglu dedicated Shadowsocks exit\nAfter=network-online.target\nWants=network-online.target\n\n[Service]\nDynamicUser=yes\nLoadCredential=config:/etc/chenglu-vps/config.json\nExecStart=/usr/local/bin/ssserver -c %d/config\nRestart=on-failure\nRestartSec=3\nNoNewPrivileges=true\nProtectSystem=strict\nProtectHome=true\nPrivateTmp=true\nRestrictAddressFamilies=AF_INET AF_UNIX\nIPAddressDeny=localhost\nIPAddressDeny=link-local\nIPAddressDeny=10.0.0.0/8\nIPAddressDeny=172.16.0.0/12\nIPAddressDeny=192.168.0.0/16\nIPAddressDeny=100.64.0.0/10\nUMask=0077\n\n[Install]\nWantedBy=multi-user.target\n';
  const install='#!/bin/sh\nset -eu\n[ "$(id -u)" -eq 0 ] || { echo "Run as root on your own Linux VPS"; exit 1; }\n[ -x /usr/local/bin/ssserver ] || { echo "Install a verified shadowsocks-rust ssserver binary first"; exit 1; }\n[ ! -e /etc/chenglu-vps ] || { echo "Existing installation: review and rotate manually; not overwriting"; exit 1; }\ncd "$(dirname "$0")"\ninstall -d -m 700 /etc/chenglu-vps\ninstall -m 600 config.json /etc/chenglu-vps/config.json\ninstall -m 644 chenglu-vps.service /etc/systemd/system/chenglu-vps.service\nsystemctl daemon-reload\nsystemctl enable --now chenglu-vps.service\nsystemctl is-active chenglu-vps.service\n';
  const readme=`澄路自建 VPS 部署资料\n固定公网 IPv4：${r.data.ip}\n端口：${r.data.port} TCP + UDP\n\n适用：你拥有的 Linux + systemd 247+ VPS；尚未连接或验证服务器。\n1. 从 https://github.com/shadowsocks/shadowsocks-rust/releases 取得匹配服务器架构、启用 hickory-dns 的 ssserver，核验来源/校验值，安装到 /usr/local/bin/ssserver。\n2. 将本目录的 config.json、chenglu-vps.service、install.sh 上传服务器私有目录（不要放网站目录）。\n3. 检查 systemd 服务文件，在服务器运行 sudo sh install.sh。脚本拒绝覆盖已有安装。\n4. 在服务商安全组和服务器防火墙仅放行 ${r.data.port}/TCP 与 UDP；SSH 只允许管理员地址。脚本不会修改防火墙。不要把管理接口暴露公网。\n5. 用 ss -lntup 核对监听，systemctl status chenglu-vps 核对服务。系统必须支持 cgroup eBPF IPAddressDeny；检查 systemd 日志确认限制生效。\n6. 后台“专属出口库存”分配到有效授权，澄路同步配置后逐条进行基础检查与 IPQS 信誉筛选，实际出口必须为 ${r.data.ip}；未通过不能进入防护。\n7. 一个库存同时分配一个授权；VPS 的独享性取决于供应商、NAT 和你的使用方式，不能由配置生成证明。\n8. 退款/解绑只停止下发本机配置。立即在 VPS 执行 sudo systemctl disable --now chenglu-vps；已发出的密钥不能靠后台删除追回。再次交付必须生成新密钥并重新检测。\n9. 服务器迁移或 IP 变化后必须更新库存、撤销旧配置并重新筛选。\n本资料含密钥，请限制文件权限为0600，使用后从下载目录移走或删除。VPS 数据中心 IP 也可能信誉不佳；不保证账号不会被封。\n`;
  this.s.audit(admin.id,'vps.plan.export',r.id,{});
  return {files:{'config.json':JSON.stringify(server,null,2)+'\n','chenglu-vps.service':service,'install.sh':install,'README.txt':readme},remoteInstalled:false};
 }
}
