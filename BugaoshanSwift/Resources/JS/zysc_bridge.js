// 志愿四川网页桥（ZyscPage 在 document-start 注入，只在主框架、只在 zysc.scyol.com）：
// 1. 网页里「证件登录」成功（auth/login 回 code 200 且带 token）时把证件号和密码交给 App，
//    由 App 询问是否保存（短信登录不带密码，不处理）
// 2. 带着 token 的接口请求回 401（登录过期）/ 434（在其它终端登录）时通知 App 自动重新登录；
//    不带 token 的请求（本来就没登录）不算
// 3. 登录页默认停在「微信登录」，App 里点了只会提示「请在微信客户端内打开链接」，切到「证件登录」
// uni.request 在 H5 上走 XMLHttpRequest（chunk-vendors 里 `new XMLHttpRequest` + onload），所以挂在 XHR 原型上。
(function () {
  if (location.host !== 'zysc.scyol.com' || window.__bgsZysc) return;
  window.__bgsZysc = true;
  var handlers = window.webkit && window.webkit.messageHandlers;
  var handler = handlers && handlers.zysc;
  if (!handler) return;
  function post(message) {
    try { handler.postMessage(message); } catch (e) {}
  }

  var expiredSent = false;
  var proto = XMLHttpRequest.prototype;
  var originalOpen = proto.open;
  var originalSend = proto.send;
  var originalSetHeader = proto.setRequestHeader;

  proto.open = function (method, url) {
    this.__bgsURL = String(url || '');
    this.__bgsToken = '';
    return originalOpen.apply(this, arguments);
  };

  proto.setRequestHeader = function (name, value) {
    if (String(name).toLowerCase() === 'token') this.__bgsToken = String(value || '');
    return originalSetHeader.apply(this, arguments);
  };

  proto.send = function (body) {
    var xhr = this;
    var url = xhr.__bgsURL || '';
    if (url.indexOf('/apiv2/zysc/') !== -1) {
      var login = null;
      if (/\/auth\/login(\?|$)/.test(url) && typeof body === 'string') {
        try {
          var form = JSON.parse(body);
          if (form && form.cardNum && form.getPwd) {
            login = { cardNum: String(form.cardNum), password: String(form.getPwd) };
          }
        } catch (e) {}
      }
      xhr.addEventListener('load', function () {
        var result;
        try { result = JSON.parse(xhr.responseText); } catch (e) { return; }
        if (!result) return;
        var code = Number(result.code);
        if (login) {
          var data = result.data;
          if (code === 200 && data && data.token && Number(data.isWeakPassword) !== 1) {
            post({ type: 'login', cardNum: login.cardNum, password: login.password });
          }
        } else if ((code === 401 || code === 434) && xhr.__bgsToken && !expiredSent) {
          expiredSent = true;
          post({ type: 'expired', code: code });
        }
      });
    }
    return originalSend.apply(this, arguments);
  };

  function preferCardLogin() {
    var tabs = document.querySelector('.login-type');
    if (!tabs || tabs.__bgsHandled) return;
    tabs.__bgsHandled = true;
    var items = tabs.querySelectorAll('.type-item');
    var wechat = null;
    var card = null;
    for (var i = 0; i < items.length; i++) {
      var text = items[i].textContent || '';
      if (text.indexOf('微信') !== -1) wechat = items[i];
      if (text.indexOf('证件') !== -1) card = items[i];
    }
    if (wechat && card && wechat.classList.contains('active')) card.click();
  }

  var scheduled = false;
  var observer = new MutationObserver(function () {
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(function () {
      scheduled = false;
      preferCardLogin();
    });
  });
  document.addEventListener('DOMContentLoaded', function () {
    observer.observe(document.body, { childList: true, subtree: true });
    preferCardLogin();
  });
})();
