/*
 * 點選標註模式。
 * 僅使用原生 DOM API 與 window.postMessage，不引入任何框架、CDN 資源或網路請求。
 * 同一支檔案依所在文件判定角色：
 *   外框端：body 的 data-edition 為 client 或 dev（client.html、dev.html），提供標註工具列按鈕與浮動面板。
 *   畫面端：body 有 data-screen-id 且位於 iframe 內，由畫面的接收端在收到 annotate:start 時載入。
 * 訊息格式：外框端送 { source: 'demo-shell', type: 'annotate:start' | 'annotate:stop' }，
 * 畫面端回 { source: 'demo-annotate-agent', type: 'annotate:ready' | 'annotate:pick' | 'annotate:cancel' }。
 */
(function () {
  'use strict';

  var SHELL_SOURCE = 'demo-shell';
  var AGENT_SOURCE = 'demo-annotate-agent';
  var MARK = 'data-demo-annotate';
  var READY_TIMEOUT_MS = 1000;
  var STYLE_KEYS = ['color', 'background-color', 'font-size', 'font-weight', 'line-height', 'margin', 'padding', 'border', 'border-radius', 'display', 'width', 'height', 'gap'];

  function cssEscape(value) {
    if (window.CSS && typeof window.CSS.escape === 'function') {
      return window.CSS.escape(value);
    }

    return String(value).replace(/[^a-zA-Z0-9_-]/g, '\\$&');
  }

  // ---------- 畫面端 ----------

  function createAgent() {
    var active = false;
    var marker = null;

    function isMarked(node) {
      return !!node && node.nodeType === 1 && (node.hasAttribute(MARK) || !!node.closest('[' + MARK + ']'));
    }

    function ensureMarker() {
      if (marker) {
        return marker;
      }

      marker = document.createElement('div');
      marker.setAttribute(MARK, 'true');
      marker.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;display:none;box-sizing:border-box;border:2px solid #4c8dff;background:rgba(76,141,255,0.15);';
      document.body.appendChild(marker);
      return marker;
    }

    function hideMarker() {
      if (marker) {
        marker.style.display = 'none';
      }
    }

    function showMarker(target) {
      var box = target.getBoundingClientRect();
      var node = ensureMarker();
      node.style.left = box.left + 'px';
      node.style.top = box.top + 'px';
      node.style.width = box.width + 'px';
      node.style.height = box.height + 'px';
      node.style.display = 'block';
    }

    function uniqueMatch(selector, target) {
      try {
        var found = document.querySelectorAll(selector);
        return found.length === 1 && found[0] === target;
      } catch (error) {
        return false;
      }
    }

    function segmentOf(node) {
      var tag = node.tagName.toLowerCase();
      var classes = Array.prototype.filter.call(node.classList, function (name) {
        return /^[A-Za-z_-][A-Za-z0-9_-]*$/.test(name);
      }).map(function (name) {
        return '.' + cssEscape(name);
      }).join('');
      var index = 1;
      var sibling = node.previousElementSibling;

      while (sibling) {
        if (sibling.tagName === node.tagName) {
          index += 1;
        }

        sibling = sibling.previousElementSibling;
      }

      return tag + classes + ':nth-of-type(' + index + ')';
    }

    function selectorOf(target) {
      if (target.id) {
        var byId = '#' + cssEscape(target.id);

        if (uniqueMatch(byId, target)) {
          return byId;
        }
      }

      var testId = target.getAttribute('data-testid');

      if (testId) {
        var byTestId = '[data-testid="' + String(testId).replace(/["\\]/g, '\\$&') + '"]';

        if (uniqueMatch(byTestId, target)) {
          return byTestId;
        }
      }

      var parts = [];
      var node = target;

      while (node && node.nodeType === 1 && node !== document.documentElement) {
        parts.unshift(segmentOf(node));

        var candidate = parts.join(' > ');

        if (uniqueMatch(candidate, target)) {
          return candidate;
        }

        node = node.parentElement;
      }

      return parts.join(' > ');
    }

    function describe(target) {
      var box = target.getBoundingClientRect();
      var computed = window.getComputedStyle(target);
      var styles = {};

      STYLE_KEYS.forEach(function (key) {
        styles[key] = computed.getPropertyValue(key);
      });

      return {
        selector: selectorOf(target),
        testId: target.getAttribute('data-testid') || '',
        rect: {
          x: Math.round(box.left),
          y: Math.round(box.top),
          width: Math.round(box.width),
          height: Math.round(box.height)
        },
        styles: styles,
        tagName: target.tagName.toLowerCase(),
        text: (target.textContent || '').trim().slice(0, 40)
      };
    }

    function post(type, payload) {
      var message = { source: AGENT_SOURCE, type: type };

      if (payload !== undefined) {
        message.payload = payload;
      }

      window.parent.postMessage(message, '*');
    }

    function onMove(event) {
      var target = event.target;

      if (!active || !target || target.nodeType !== 1 || isMarked(target) || target === document.documentElement || target === document.body) {
        hideMarker();
        return;
      }

      showMarker(target);
    }

    function onClick(event) {
      var target = event.target;

      if (!active || !target || target.nodeType !== 1 || isMarked(target)) {
        return;
      }

      event.preventDefault();
      event.stopPropagation();
      post('annotate:pick', describe(target));
    }

    function onKey(event) {
      if (active && event.key === 'Escape') {
        stop();
        post('annotate:cancel');
      }
    }

    function start() {
      if (!active) {
        active = true;
        document.addEventListener('mouseover', onMove, true);
        document.addEventListener('click', onClick, true);
        document.addEventListener('keydown', onKey, true);
      }

      post('annotate:ready');
    }

    function stop() {
      active = false;
      document.removeEventListener('mouseover', onMove, true);
      document.removeEventListener('click', onClick, true);
      document.removeEventListener('keydown', onKey, true);
      hideMarker();
    }

    return { start: start, stop: stop };
  }

  // ---------- 外框端 ----------

  function createShell() {
    var shell = window.DemoShell;
    var toggle = document.getElementById('inspectToggle');

    if (!shell || !toggle) {
      return;
    }

    var frame = shell.getFrame();
    var inspectOn = false;
    var readyTimer = null;
    var items = [];
    var pending = null;
    var panel = null;
    var body = null;
    var message = '';
    var loadHandler = null;

    function frameWindow() {
      return frame ? frame.contentWindow : null;
    }

    function send(type) {
      var target = frameWindow();

      if (target) {
        target.postMessage({ source: SHELL_SOURCE, type: type }, '*');
      }
    }

    function clearReadyTimer() {
      if (readyTimer !== null) {
        window.clearTimeout(readyTimer);
        readyTimer = null;
      }
    }

    function clearLoadHandler() {
      if (loadHandler !== null) {
        frame.removeEventListener('load', loadHandler);
        loadHandler = null;
      }
    }

    // 送出標註開始訊息並啟動接收端逾時計時；同一時間只保留一個計時器。
    function sendStartAndWaitReady() {
      clearReadyTimer();
      send('annotate:start');
      readyTimer = window.setTimeout(function () {
        readyTimer = null;
        message = '此畫面缺少標註接收端，無法點選標註（畫面以舊版範本產生）';
        render();
      }, READY_TIMEOUT_MS);
    }

    function frameWidthText() {
      var wrap = frame && frame.parentNode;
      var width = wrap && wrap.style ? wrap.style.width : '';

      return width ? width.replace(/px$/, '') + ' px' : '自適應';
    }

    function buildPrompt() {
      var data = window.DemoData || {};
      var lines = ['請依下列 Demo 標註修改畫面。', 'Demo：' + (data.title || 'UI Demo')];

      items.forEach(function (item, index) {
        var styles = STYLE_KEYS.map(function (key) {
          return key + '=' + (item.pick.styles && item.pick.styles[key] !== undefined ? item.pick.styles[key] : '');
        }).join('; ');
        var rect = item.pick.rect || {};

        lines.push('[' + (index + 1) + '] 畫面：' + item.screenId + '（' + item.screenName + '）');
        lines.push('元素：' + item.pick.selector);
        lines.push('data-testid：' + (item.pick.testId || '無'));
        lines.push('位置：x=' + rect.x + ', y=' + rect.y + ', w=' + rect.width + ', h=' + rect.height + '（px，相對畫面可視區；外框寬度 ' + item.frameWidth + '）');
        lines.push('樣式：' + styles);
        lines.push('修改意見：' + item.comment);
      });

      return lines.join('\n');
    }

    function copyText(text) {
      function fallbackCopy() {
        var area = document.createElement('textarea');
        area.value = text;
        area.setAttribute('readonly', 'readonly');
        area.style.position = 'fixed';
        area.style.left = '-9999px';
        document.body.appendChild(area);
        area.select();

        var copied = false;

        try {
          copied = document.execCommand('copy');
        } catch (error) {
          copied = false;
        }

        document.body.removeChild(area);
        return copied;
      }

      function showManual() {
        render({ manualText: text });
      }

      if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
        navigator.clipboard.writeText(text).then(function () {
          message = '已複製 prompt。';
          render();
        }, function () {
          if (fallbackCopy()) {
            message = '已複製 prompt。';
            render();
          } else {
            showManual();
          }
        });
        return;
      }

      if (fallbackCopy()) {
        message = '已複製 prompt。';
        render();
      } else {
        showManual();
      }
    }

    function addText(parent, tag, text, className) {
      var node = document.createElement(tag);
      node.textContent = text;

      if (className) {
        node.className = className;
      }

      parent.appendChild(node);
      return node;
    }

    function addButton(parent, text, handler) {
      var button = document.createElement('button');
      button.type = 'button';
      button.className = 'shell-btn';
      button.textContent = text;
      button.addEventListener('click', handler);
      parent.appendChild(button);
      return button;
    }

    function ensurePanel() {
      if (panel) {
        return;
      }

      panel = document.createElement('aside');
      panel.className = 'shell-inspect-panel';
      panel.setAttribute('role', 'dialog');
      panel.setAttribute('aria-label', '標註');
      body = document.createElement('div');
      body.className = 'shell-inspect-body';
      panel.appendChild(body);
      // 色彩變數定義在 .shell-root，面板放在同一層才取得樣式。
      (document.querySelector('.shell-root') || document.body).appendChild(panel);
    }

    function closePanel() {
      if (panel) {
        panel.parentNode.removeChild(panel);
        panel = null;
        body = null;
      }
    }

    function render(options) {
      var manualText = options && options.manualText;

      if (!pending && items.length === 0 && !message && !manualText) {
        closePanel();
        return;
      }

      ensurePanel();

      while (body.firstChild) {
        body.removeChild(body.firstChild);
      }

      var header = document.createElement('div');
      header.className = 'shell-inspect-header';
      addText(header, 'strong', '標註');
      addButton(header, '關閉', function () {
        pending = null;
        message = '';
        closePanel();
      });
      body.appendChild(header);

      if (message) {
        addText(body, 'p', message, 'shell-inspect-message');
      }

      if (pending) {
        var pick = pending;
        addText(body, 'p', '元素：' + pick.selector, 'shell-inspect-line');
        addText(body, 'p', '標籤：' + pick.tagName + (pick.testId ? '，data-testid：' + pick.testId : '') + (pick.text ? '，文字：' + pick.text : ''), 'shell-inspect-line');
        addText(body, 'p', '位置：x=' + pick.rect.x + ', y=' + pick.rect.y + ', w=' + pick.rect.width + ', h=' + pick.rect.height, 'shell-inspect-line');
        addText(body, 'p', '樣式：' + STYLE_KEYS.map(function (key) {
          return key + '=' + pick.styles[key];
        }).join('; '), 'shell-inspect-line shell-inspect-styles');

        var area = document.createElement('textarea');
        area.className = 'shell-inspect-input';
        area.rows = 3;
        area.setAttribute('aria-label', '修改意見');
        area.placeholder = '修改意見';
        body.appendChild(area);

        var actions = document.createElement('div');
        actions.className = 'shell-inspect-actions';
        addButton(actions, '加入清單', function () {
          var screen = shell.getCurrentScreen();

          items.push({
            screenId: screen ? screen.id : '',
            screenName: screen ? screen.name : '',
            frameWidth: frameWidthText(),
            pick: pick,
            comment: area.value.trim()
          });
          pending = null;
          message = '已加入清單。';
          render();
        });
        body.appendChild(actions);
      }

      if (items.length > 0) {
        addText(body, 'p', '清單（' + items.length + ' 筆）', 'shell-inspect-subheading');
        var list = document.createElement('ol');
        list.className = 'shell-inspect-list';
        items.forEach(function (item) {
          var entry = document.createElement('li');
          entry.textContent = item.screenName + '：' + item.pick.selector + '，' + (item.comment || '（未填修改意見）');
          list.appendChild(entry);
        });
        body.appendChild(list);

        var listActions = document.createElement('div');
        listActions.className = 'shell-inspect-actions';
        addButton(listActions, '複製 prompt', function () {
          copyText(buildPrompt());
        });
        addButton(listActions, '清除清單', function () {
          items = [];
          message = '';
          render();
        });
        body.appendChild(listActions);
      }

      if (manualText) {
        addText(body, 'p', '請按 Ctrl+C 複製', 'shell-inspect-message');
        var manual = document.createElement('textarea');
        manual.className = 'shell-inspect-input';
        manual.rows = 8;
        manual.readOnly = true;
        manual.value = manualText;
        body.appendChild(manual);
        manual.focus();
        manual.select();
      }

      message = '';
    }

    function applyToggleState() {
      toggle.disabled = !shell.getCurrentScreen();
      toggle.textContent = '標註模式：' + (inspectOn ? '開' : '關');
      toggle.setAttribute('aria-pressed', String(inspectOn));
    }

    function startInspect() {
      if (!shell.getCurrentScreen()) {
        return;
      }

      shell.setAnnotation(false);
      inspectOn = true;
      applyToggleState();
      sendStartAndWaitReady();
    }

    function stopInspect() {
      if (inspectOn) {
        send('annotate:stop');
      }

      inspectOn = false;
      pending = null;
      clearReadyTimer();
      clearLoadHandler();
      applyToggleState();
    }

    toggle.addEventListener('click', function () {
      if (inspectOn) {
        stopInspect();
        render();
      } else {
        startInspect();
      }
    });

    window.addEventListener('message', function (event) {
      var data = event.data;

      if (event.source !== frameWindow() || !data || data.source !== AGENT_SOURCE) {
        return;
      }

      if (data.type === 'annotate:ready') {
        clearReadyTimer();
      } else if (data.type === 'annotate:pick' && inspectOn && data.payload) {
        pending = data.payload;
        render();
      } else if (data.type === 'annotate:cancel') {
        stopInspect();
        render();
      }
    });

    document.addEventListener('demo-shell:annotation-change', function (event) {
      if (event.detail && event.detail.on && inspectOn) {
        stopInspect();
        render();
      }
    });

    document.addEventListener('demo-shell:screen-change', function () {
      pending = null;
      applyToggleState();

      if (!inspectOn) {
        return;
      }

      // 先清除前一次畫面切換遺留的計時器與 load 監聽，只保留最新一次。
      clearReadyTimer();
      clearLoadHandler();
      loadHandler = function () {
        clearLoadHandler();

        if (inspectOn) {
          sendStartAndWaitReady();
        }
      };
      frame.addEventListener('load', loadHandler);
      render();
    });

    applyToggleState();
  }

  var edition = document.body ? document.body.getAttribute('data-edition') : null;

  if (edition === 'client' || edition === 'dev') {
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', createShell);
    } else {
      createShell();
    }
  } else if (document.body && document.body.hasAttribute('data-screen-id') && window.parent !== window) {
    window.DemoAnnotateAgent = createAgent();
  }
})();
