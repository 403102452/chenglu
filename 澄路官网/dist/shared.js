'use strict';

window.ChengluUI = {
  brand: '<a class="brand" href="/#/"><span class="brand-icon"><svg viewBox="0 0 28 28" fill="none" aria-hidden="true"><path d="M7 7h7v7H7zM14 14h7v7h-7z" stroke="currentColor" stroke-width="1.8"/><path d="M14 7h7v7M7 14v7h7" stroke="currentColor" stroke-width="1.8" opacity=".55"/></svg></span><strong>澄路</strong><span class="brand-en">Chenglu</span></a>',

  navItems: [
    ['', '首页', '/#/'],
    ['shop', '价格', '/#/shop'],
    ['tech', '技术', '/#/tech'],
    ['guide', '教程', '/#/guide'],
    ['help', '帮助', '/#/help'],
    ['me', '我的', '/account.html']
  ],

  header(active = '', authenticated = false) {
    const links = this.navItems.map(([id, label, href]) =>
      `<a href="${href}" data-nav-id="${id}" ${id === active ? 'aria-current="page"' : ''}>${label}</a>`
    ).join('');
    const authBtns = authenticated
      ? '<a class="button primary compact" href="/account.html">我的账户</a>'
      : '<a class="button compact nav-login" href="/account.html">登录</a><a class="button primary compact" href="/account.html?auth=register">注册</a>';
    const mobileAcct = authenticated
      ? '<span>已登录账户</span><a class="button primary compact" href="/account.html">进入账户</a>'
      : '<span>尚未登录</span><a class="button compact" href="/account.html">登录</a>';
    return `<header class="site-header" data-header>
      <div class="nav wrap">
        ${this.brand}
        <nav class="nav-links" aria-label="主导航">${links}</nav>
        <div class="nav-end">
          <div class="nav-auth">${authBtns}</div>
          <button type="button" class="nav-menu-btn" data-mobile-menu-toggle aria-label="展开导航菜单" aria-expanded="false" aria-controls="mobile-menu">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true"><path d="M4 7h16M4 12h16M4 17h16"/></svg>
          </button>
        </div>
      </div>
      <div class="mobile-menu" id="mobile-menu" hidden>
        <nav class="mobile-menu-links" aria-label="移动端主导航">${links}</nav>
        <div class="mobile-menu-acct">${mobileAcct}</div>
      </div>
    </header>`;
  },

  footer() {
    const links = [
      ['download', '下载'],
      ['install/mac', '安装说明'],
      ['guide', '教程'],
      ['help', '常见问题'],
      ['refund', '封号退款计算器'],
      ['notices', '公告'],
      ['terms', '用户协议'],
      ['disclaimer', '免责声明'],
      ['buy', '联系客服'],
      ['status', '服务状态']
    ].map(([id, label]) =>
      id === 'status'
        ? `<a href="/#/${id}" class="ft-status-link"><i class="svc-dot ok" aria-hidden="true"></i>${label}</a>`
        : `<a href="/#/${id}">${label}</a>`
    ).join('');
    return `<footer class="site-footer">
      <div class="footer-inner">
        <nav class="ft-links" aria-label="页脚">${links}</nav>
        <div class="ft-legal">
          <span>售后渠道：<a href="/account.html?view=tickets">站内客服</a></span>
          <span class="ft-sep" aria-hidden="true">·</span>
          <span>© 2026 澄路 Chenglu</span>
        </div>
        <p class="ft-tm">Claude、ChatGPT 等名称和图标是 Anthropic、OpenAI 等公司的商标，澄路与这些公司没有关联。</p>
      </div>
    </footer>`;
  },

  supportWidget() {
    return `<div class="cs-root" data-cs-root>
      <section class="cs-panel" id="cs-panel" role="dialog" aria-label="在线客服" hidden>
        <header class="cs-hd">
          <div class="cs-hd-title">
            <i class="svc-dot ok" aria-hidden="true"></i>
            <div>
              <strong>在线客服</strong>
              <small>自助先答疑，输入「转人工」提交工单</small>
            </div>
          </div>
          <button type="button" class="cs-close" data-cs-close aria-label="关闭客服窗口">×</button>
        </header>
        <div class="cs-log" id="cs-log" aria-live="polite">
          <div class="cs-msg bot">
            <small>在线客服 · 自助答疑</small>
            <p>你好！关于全套/单独软件、封号退款、激活安装或订单进度，可以直接发消息问我，也可以点下方快捷问题。</p>
            <div class="cs-quick">
              <button type="button" data-cs-quick="怎么购买和激活？">怎么购买？</button>
              <button type="button" data-cs-quick="封号了怎么退款？">封号怎么退？</button>
              <button type="button" data-cs-quick="一台电脑还是多台？">设备限制</button>
              <button type="button" data-cs-quick="转人工">转人工客服</button>
            </div>
          </div>
        </div>
        <div class="cs-ft" data-cs-mode="chat">
          <form class="cs-form" data-cs-form data-form="access-support-bot">
            <input type="text" name="q" placeholder="描述问题，或输入「转人工」" autocomplete="off" aria-label="输入咨询内容">
            <button type="submit" class="cs-send" aria-label="发送">
              <svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M10 15V5M5.5 9.5 10 5l4.5 4.5"/></svg>
            </button>
          </form>
          <div class="cs-tools">
            <span>自助答疑 · 实时响应</span>
            <button type="button" class="cs-human-link" data-cs-human>转人工</button>
          </div>
        </div>
        <div class="cs-ft cs-human-box" data-cs-mode="human" hidden>
          <p class="cs-human-tip">在这里提交会直接生成后台工单。请登录澄路账户，回复可在客户中心查看。</p>
          <form data-support-request data-form="access-support-request">
            <label class="field">关联订单号（选填）<input name="order_id" maxlength="50"></label>
            <label class="field">问题标题<input name="subject" maxlength="120" required></label>
            <label class="field">具体情况<textarea name="body" maxlength="4000" required placeholder="请说明问题，不要填写密码或密钥"></textarea></label>
            <p data-support-result role="status"></p><button class="button primary compact" type="submit">提交给后台客服</button>
          </form>
          <div class="cs-human-actions"><a class="button compact" data-configured-contact hidden rel="noopener" target="_blank"></a>
            <a class="button primary compact" href="/account.html?view=tickets">前往提交站内工单</a>
            <button type="button" class="button compact" data-cs-back>返回自助答疑</button>
          </div>
        </div>
      </section>
      <button type="button" class="cs-fab" data-cs-toggle aria-expanded="false" aria-controls="cs-panel">
        <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 11.5a8.38 8.38 0 0 1-.9 3.8 8.5 8.5 0 0 1-7.6 4.7 8.38 8.38 0 0 1-3.8-.9L3 21l1.9-5.7a8.38 8.38 0 0 1-.9-3.8 8.5 8.5 0 0 1 4.7-7.6 8.38 8.38 0 0 1 3.8-.9h.5a8.48 8.48 0 0 1 8 8v.5Z"/></svg>
        <span>在线客服</span>
      </button>
    </div>`;
  },

  copyText(text, triggerEl) {
    const value = String(text ?? '').trim();
    if (!value) return Promise.resolve(false);
    const done = () => {
      if (triggerEl) {
        const labelEl = triggerEl.querySelector('span') || triggerEl;
        const oldText = labelEl.textContent;
        labelEl.textContent = '已复制';
        triggerEl.classList.add('is-copied');
        clearTimeout(triggerEl._copyTimer);
        triggerEl._copyTimer = setTimeout(() => {
          labelEl.textContent = oldText;
          triggerEl.classList.remove('is-copied');
        }, 1800);
      }
      const toast = document.querySelector('#toast');
      if (toast) {
        toast.textContent = '已复制到剪贴板';
        toast.classList.add('toast-visible');
        clearTimeout(window._chengluToastTimer);
        window._chengluToastTimer = setTimeout(() => toast.classList.remove('toast-visible'), 2200);
      }
      return true;
    };
    if (navigator.clipboard && navigator.clipboard.writeText) {
      return navigator.clipboard.writeText(value).then(done).catch(() => {
        const ta = document.createElement('textarea');
        ta.value = value;
        ta.style.cssText = 'position:fixed;opacity:0;pointer-events:none';
        document.body.appendChild(ta);
        ta.select();
        try { document.execCommand('copy'); } catch {}
        ta.remove();
        return done();
      });
    }
    const ta = document.createElement('textarea');
    ta.value = value;
    ta.style.cssText = 'position:fixed;opacity:0;pointer-events:none';
    document.body.appendChild(ta);
    ta.select();
    try { document.execCommand('copy'); } catch {}
    ta.remove();
    return Promise.resolve(done());
  },

  answerSupport(question) {
    const q = String(question || '').trim();
    if (!q) return null;
    if (/转人工|人工|客服|工单|投诉/.test(q)) return { human: true, text: '已切换到人工入口。填写下方表单，提交后会直接生成后台工单。' };
    if (/退|封号|赔|计算/.test(q)) return { text: '退款金额与范围以你的订单成交分项及条款为准。可在客户中心申请单项退款，商家处理结果会同步到订单。' };
    if (/买|下单|价格|多少钱|怎么购|激活/.test(q)) return { text: '注册登录后在「价格」页查看当前售价并选择套餐。提交后订单进入后台；确认商家报价、核实付款并完成交付后，可在客户中心领取授权或账号。' };
    if (/几台|多台|设备|换电脑|绑定/.test(q)) return { text: '设备数量和换机方式以你的授权方案为准。如需更换电脑，请提交工单，由商家核对并处理旧设备及线路凭据。' };
    if (/下载|安装|mac|win|intel|系统/.test(q)) return { text: '可在「教程」或「下载」页查看商家已发布的安装包与系统要求。尚未配置下载地址的版本暂不能下载。' };
    if (/续费|到期|升级/.test(q)) return { text: '全套按月续费（通道与账号一起续），到期未续会停用通道并收回账号，但买断的软件仍可接自己的出口使用。续费可在「我的 → 订单」或商城「全套续费」提交。' };
    if (/订单|进度|发货|授权码/.test(q)) return { text: '登录「我的 → 我的订单」即可查看每笔订单的实时状态、付款说明、交付内容与进度时间线；每笔订单也支持独立详情视图。' };
    return { text: '已收到你的问题。你可以查看「帮助」页常见问题，或点击下方「转人工」提交站内工单，由人工客服核实后回复。' };
  }
};

(function bindSharedChrome() {
  if (window._chengluSharedBound) return;
  window._chengluSharedBound = true;

  function closeMobileMenu() {
    const menu = document.querySelector('#mobile-menu');
    const btn = document.querySelector('[data-mobile-menu-toggle]');
    if (menu && !menu.hidden) {
      menu.hidden = true;
      if (btn) btn.setAttribute('aria-expanded', 'false');
    }
  }

  function setCsMode(panel, mode) {
    if (!panel) return;
    panel.dataset.csActive=mode;
    panel.querySelectorAll('.cs-ft').forEach(el => {
      el.hidden = el.dataset.csMode !== mode;
    });
  }

  function appendCsMessage(panel, role, text) {
    const log = panel.querySelector('#cs-log');
    if (!log) return;
    const div = document.createElement('div');
    div.className = 'cs-msg ' + role;
    const small = document.createElement('small');
    small.textContent = role === 'user' ? '我' : '在线客服 · 自助答疑';
    const p = document.createElement('p');
    p.textContent = text;
    div.append(small, p);
    log.appendChild(div);
    log.scrollTop = log.scrollHeight;
  }

  function handleCsAsk(panel, text) {
    const q = String(text || '').trim();
    if (!q) return;
    appendCsMessage(panel, 'user', q);
    const ans = window.ChengluUI.answerSupport(q);
    if (ans) {
      appendCsMessage(panel, 'bot', ans.text);
      if (ans.human) setCsMode(panel, 'human');
    }
  }

  document.addEventListener('click', e => {
    const copyBtn = e.target.closest('[data-copy-text]');
    if (copyBtn) {
      window.ChengluUI.copyText(copyBtn.dataset.copyText, copyBtn);
      return;
    }

    const menuBtn = e.target.closest('[data-mobile-menu-toggle]');
    if (menuBtn) {
      const menu = document.querySelector('#mobile-menu');
      if (menu) {
        const opening = menu.hidden;
        menu.hidden = !opening;
        menuBtn.setAttribute('aria-expanded', String(opening));
      }
      return;
    }

    if (e.target.closest('#mobile-menu a')) {
      closeMobileMenu();
      return;
    }

    if (!e.target.closest('.site-header')) {
      closeMobileMenu();
    }

    const csToggle = e.target.closest('[data-cs-toggle]');
    if (csToggle) {
      const panel = document.querySelector('#cs-panel');
      if (panel) {
        const opening = panel.hidden;
        panel.hidden = !opening;
        csToggle.setAttribute('aria-expanded', String(opening));
        if (opening) {
          const inp = panel.querySelector('.cs-form input');
          if (inp) setTimeout(() => inp.focus(), 60);
        }
      }
      return;
    }

    if (e.target.closest('[data-cs-close]')) {
      const panel = document.querySelector('#cs-panel');
      const btn = document.querySelector('[data-cs-toggle]');
      if (panel) panel.hidden = true;
      if (btn) btn.setAttribute('aria-expanded', 'false');
      return;
    }

    const quick = e.target.closest('[data-cs-quick]');
    if (quick) {
      const panel = document.querySelector('#cs-panel');
      if (panel) handleCsAsk(panel, quick.dataset.csQuick);
      return;
    }

    if (e.target.closest('[data-cs-human]')) {
      const panel = document.querySelector('#cs-panel');
      if (panel) {
        setCsMode(panel, 'human');
        appendCsMessage(panel, 'bot', '请在下方填写具体情况，提交后直接进入后台工单。');
      }
      return;
    }

    if (e.target.closest('[data-cs-back]')) {
      const panel = document.querySelector('#cs-panel');
      if (panel) setCsMode(panel, 'chat');
    }
  });

  document.addEventListener('submit', e => {
    const csForm = e.target.closest('[data-cs-form]');
    if (!csForm) return;
    e.preventDefault();
    const input = csForm.querySelector('input[name="q"]');
    const panel = document.querySelector('#cs-panel');
    if (input && panel && input.value.trim()) {
      handleCsAsk(panel, input.value);
      input.value = '';
    }
  });

  document.addEventListener('keydown', e => {
    if (e.key === 'Escape') {
      closeMobileMenu();
      const panel = document.querySelector('#cs-panel');
      const btn = document.querySelector('[data-cs-toggle]');
      if (panel && !panel.hidden) {
        panel.hidden = true;
        if (btn) btn.setAttribute('aria-expanded', 'false');
      }
    }
  });
})();

// Only an explicit submission creates a backend ticket; self-service questions stay local.
document.addEventListener('submit',async e=>{
 const form=e.target.closest('[data-support-request]');if(!form)return;e.preventDefault();const button=form.querySelector('[type=submit]');if(button.disabled)return;button.disabled=true;const status=form.querySelector('[data-support-result]');status.textContent='正在提交…';
 try{
  const meResponse=await fetch('/api/me'),me=await meResponse.json();if(!meResponse.ok||!me.user)throw Error('请先登录澄路账户，再提交问题；也可以前往客户中心创建工单。');
  const values=Object.fromEntries(new FormData(form));form.dataset.requestKey ||= crypto.randomUUID();
  const response=await fetch('/api/tickets',{method:'POST',headers:{'Content-Type':'application/json','X-CSRF-Token':me.csrf},body:JSON.stringify({...values,request_key:form.dataset.requestKey})});const result=await response.json();if(!response.ok)throw Error(result.error||'提交未完成，请重试');
  status.textContent='已进入后台，工单号：'+result.id+'。可到客户中心查看回复。';button.textContent='已提交';
 }catch(error){status.textContent=error.message;button.disabled=false}
});
ChengluUI.applyContact=function(settings){
 for(const link of document.querySelectorAll('[data-configured-contact]')){
  let url;try{url=new URL(settings.contactUrl)}catch{}
  const valid=url?.protocol==='https:'&&!url.username&&!url.password;link.hidden=!valid;
  if(valid){link.href=url.href;link.textContent=settings.contactLabel||'联系商家'}else{link.removeAttribute('href');link.textContent=''}
 }
};
