/*
 * 點選標註。
 * 僅使用原生 DOM API 與 window.postMessage，不引入任何框架、CDN 資源或網路請求。
 * 同一支檔案依所在文件判定角色：
 *   外框端：body 的 data-edition 為 client 或 dev（client.html、dev.html），提供標註工具列按鈕與右側面板的「標註」分頁。
 *   畫面端：body 有 data-screen-id 且位於 iframe 內，由畫面底部的啟動腳本載入，載入即執行。
 * 訊息一律由 shell.js 與畫面端收發，格式見 shell.js 檔首；標註面板只透過 window.DemoShell 與
 * demo-shell: 事件取得狀態。
 */
(function () {
  'use strict';

  var SHELL_SOURCE = 'demo-shell';
  var AGENT_SOURCE = 'demo-annotate-agent';
  var MARK = 'data-demo-annotate';
  var POLL_MS = 100;
  // 觸控在螢幕上移動超過這個距離（px）視為捲動或拖曳，不算點選
  var TAP_MOVE_LIMIT = 10;
  var VIEW_HINT = '目前只能查看。要新增、修改或刪除，請切到「編輯」。';
  var TEXT_EDITING_REASON = '先儲存或取消說明文字的編輯';
  var LAYER_SCHEMA = 'ui-demo-annotation-layer.v1';
  var LAYER_COLORS = ['#0b7285', '#5f3dc4', '#237032', '#a61e4d', '#7a5c00', '#495057'];
  var NOTE_LIMIT = 500;
  var COMMENT_LIMIT = 4000;
  var SELECTOR_LIMIT = 2000;
  var NAME_LIMIT = 60;
  var TEXT_LIMIT = 200;
  var FILE_LIMIT = 2 * 1024 * 1024;
  var REPEAT_CLICK_MS = 500;
  var RECT_KEYS = ['x', 'y', 'width', 'height'];
  var STYLE_KEYS = ['color', 'background-color', 'font-size', 'font-weight', 'line-height', 'margin', 'padding', 'border', 'border-radius', 'display', 'width', 'height', 'gap'];

  function cssEscape(value) {
    if (window.CSS && typeof window.CSS.escape === 'function') {
      return window.CSS.escape(value);
    }

    return String(value).replace(/[^a-zA-Z0-9_-]/g, '\\$&');
  }

  // ---------- 畫面端 ----------

  function createAgent() {
    var inspect = false;
    var marker = null;
    // 外框每次載入畫面時附在網址的編號，用來分辨較早那次載入的回報
    var loadId = (/[?&]shell-load=(\d+)/.exec(window.location.search) || [])[1] || '';
    var docId = Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10);
    var openDialogs = [];
    var lastState = '';
    var tracked = [];
    var lastRects = '';
    var frameRequest = null;
    var pointer = null;
    var pointerRequest = null;
    var pointerIsTouch = false;
    var touchStart = null;
    var BLOCKED_EVENTS = ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click', 'dblclick'];

    function isMarked(node) {
      return !!node && node.nodeType === 1 && (node.hasAttribute(MARK) || !!node.closest('[' + MARK + ']'));
    }

    function ensureMarker() {
      if (marker) {
        return marker;
      }

      marker = document.createElement('div');
      marker.setAttribute(MARK, 'true');
      marker.style.cssText = 'position:fixed;margin:0;z-index:2147483647;pointer-events:none;display:none;box-sizing:border-box;border:2px solid #4c8dff;background:rgba(76,141,255,0.15);';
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
      // 以 showModal 開啟的彈窗位於瀏覽器頂層，標示框須放在彈窗內才看得到
      var host = target.closest('dialog[open]') || document.body;

      if (node.parentNode !== host) {
        host.appendChild(node);
      }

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
      // 開啟彈窗時常在 body 加上暫時的 class，寫進選取器後會在彈窗關閉時對不到
      if (node === document.body) {
        return 'body';
      }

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

      var anchor = target.getAttribute('data-anchor');

      if (anchor) {
        var byAnchor = '[data-anchor="' + String(anchor).replace(/["\\]/g, '\\$&') + '"]';

        if (uniqueMatch(byAnchor, target)) {
          return byAnchor;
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
      var message = { source: AGENT_SOURCE, type: type, docId: docId, load: loadId };

      Object.keys(payload || {}).forEach(function (key) {
        message[key] = payload[key];
      });

      window.parent.postMessage(message, '*');
    }

    function isVisible(node) {
      return node.getClientRects().length > 0 && window.getComputedStyle(node).visibility !== 'hidden';
    }

    function visibleNodes(selector) {
      return Array.prototype.filter.call(document.querySelectorAll(selector), isVisible);
    }

    // 目前子頁取可見者中文件順序最後一個；彈窗依開啟先後排列。
    function readState() {
      var views = visibleNodes('[data-view-id]');
      var visibleDialogs = visibleNodes('[data-dialog-id]');

      openDialogs = openDialogs.filter(function (node) {
        return visibleDialogs.indexOf(node) >= 0;
      });
      visibleDialogs.forEach(function (node) {
        if (openDialogs.indexOf(node) < 0) {
          openDialogs.push(node);
        }
      });

      return {
        screenId: document.body.getAttribute('data-screen-id') || '',
        viewId: views.length > 0 ? views[views.length - 1].getAttribute('data-view-id') : '',
        dialogIds: openDialogs.map(function (node) {
          return node.getAttribute('data-dialog-id');
        })
      };
    }

    function sendState(showFailed) {
      var state = readState();
      var key = JSON.stringify(state);

      if (showFailed === undefined && key === lastState) {
        return;
      }

      lastState = key;
      state.showFailed = !!showFailed;
      dropTouch();
      post('screen:state', state);
    }

    function showView(viewId) {
      var failed = false;

      try {
        if (typeof window.showDemoView === 'function') {
          window.showDemoView(viewId);
        }
      } catch (error) {
        failed = true;
        window.console.error(error);
      }

      if (viewId && readState().viewId !== viewId) {
        failed = true;
      }

      sendState(failed);
    }

    function findTarget(item) {
      var found;

      try {
        found = document.querySelectorAll(item.selector);
      } catch (error) {
        return null;
      }

      if (found.length !== 1 || (item.tagName && found[0].tagName.toLowerCase() !== item.tagName)) {
        return null;
      }

      return found[0];
    }

    // 元素在可視區與可捲動祖先範圍內的部分；完全看不到時回傳 null
    function visibleRect(node) {
      var box = node.getBoundingClientRect();
      var left = Math.max(box.left, 0);
      var top = Math.max(box.top, 0);
      var right = Math.min(box.right, document.documentElement.clientWidth);
      var bottom = Math.min(box.bottom, document.documentElement.clientHeight);
      var parent = window.getComputedStyle(node).position === 'fixed' ? null : node.parentElement;

      while (parent && parent !== document.body && parent !== document.documentElement) {
        var style = window.getComputedStyle(parent);

        if (style.overflowX !== 'visible' || style.overflowY !== 'visible') {
          var clip = parent.getBoundingClientRect();
          left = Math.max(left, clip.left + parent.clientLeft);
          top = Math.max(top, clip.top + parent.clientTop);
          right = Math.min(right, clip.left + parent.clientLeft + parent.clientWidth);
          bottom = Math.min(bottom, clip.top + parent.clientTop + parent.clientHeight);
        }

        parent = style.position === 'fixed' ? null : parent.parentElement;
      }

      return right > left && bottom > top ? { x: left, y: top, width: right - left, height: bottom - top } : null;
    }

    // 編號所在的右上角是否被彈窗蓋住。彈窗本身可能是鋪滿畫面的遮罩，此時只有內容才算蓋住
    function isCovered(node, rect) {
      if (openDialogs.length === 0) {
        return false;
      }

      var x = rect.x + rect.width - 1;
      var y = rect.y + 1;
      var hit = document.elementFromPoint(x, y);
      var dialog = hit && hit.closest('dialog[open], [data-dialog-id]');

      if (!dialog || dialog.contains(node)) {
        return false;
      }

      if (hit !== dialog) {
        return true;
      }

      var box = dialog.getBoundingClientRect();
      var full = box.width >= document.documentElement.clientWidth && box.height >= document.documentElement.clientHeight;

      return !full && containsPoint(box, x, y);
    }

    function measure(item) {
      var node = findTarget(item);
      var rect = node && isVisible(node) ? visibleRect(node) : null;

      if (rect && isCovered(node, rect)) {
        rect = null;
      }

      return {
        key: item.key,
        status: !node ? 'missing' : rect ? 'visible' : 'hidden',
        x: rect ? Math.round(rect.x) : 0,
        y: rect ? Math.round(rect.y) : 0,
        width: rect ? Math.round(rect.width) : 0,
        height: rect ? Math.round(rect.height) : 0
      };
    }

    // 有追蹤項目時逐格計算位置，只在結果改變時送出
    function trackFrame() {
      frameRequest = null;

      if (tracked.length === 0) {
        return;
      }

      var result = tracked.map(measure);
      var key = JSON.stringify(result);

      if (key !== lastRects) {
        lastRects = key;
        post('marks:rects', { items: result });
      }

      frameRequest = window.requestAnimationFrame(trackFrame);
    }

    function setTracked(list) {
      tracked = list.filter(function (item) {
        return !!item && typeof item.key === 'string' && typeof item.selector === 'string';
      });
      lastRects = '';

      if (tracked.length > 0 && frameRequest === null) {
        frameRequest = window.requestAnimationFrame(trackFrame);
      }
    }

    // 編號畫在外框疊層且不攔截指標，由畫面端回報指標位置供外框判斷；每格最多送一次
    function queuePointer(next) {
      pointer = next;

      if (tracked.length > 0 && pointerRequest === null) {
        pointerRequest = window.requestAnimationFrame(function () {
          pointerRequest = null;
          post('marks:pointer', pointer || {});
        });
      }
    }

    function onPointerMove(event) {
      pointerIsTouch = event.pointerType === 'touch';
      queuePointer({ x: event.clientX, y: event.clientY });
    }

    // 子頁或彈窗改變後，先前觸控的位置不再對應畫面上的元素，按住中的觸控放開時也不回報。
    // 滑鼠的位置不捨棄，尚未送出者照常送出
    function dropTouch() {
      touchStart = null;

      if (pointerIsTouch) {
        pointer = null;
      }
    }

    // 觸控按下時還分不出點選、捲動或拖曳，等放開手指才回報位置
    function onPointerDown(event) {
      if (event.pointerType === 'touch') {
        // 預覽可能縮小，以螢幕座標計算才是手指實際移動的距離
        touchStart = { id: event.pointerId, x: event.screenX, y: event.screenY };
      } else {
        onPointerMove(event);
      }
    }

    function onHoverMove(event) {
      if (event.pointerType !== 'touch') {
        onPointerMove(event);
      } else if (touchStart && event.pointerId === touchStart.id &&
        Math.hypot(event.screenX - touchStart.x, event.screenY - touchStart.y) > TAP_MOVE_LIMIT) {
        touchStart = null;
        queuePointer(null);
      }
    }

    function onPointerUp(event) {
      if (event.pointerType !== 'touch') {
        onPointerMove(event);
      } else if (touchStart && event.pointerId === touchStart.id) {
        touchStart = null;
        onPointerMove(event);
      }
    }

    // 觸控放開手指也會觸發離開，保留位置讓說明留在畫面上
    function onPointerOut(event) {
      if (!event.relatedTarget && event.pointerType !== 'touch') {
        queuePointer(null);
      }
    }

    // 看不見、透明或位於收合內容中的元素不列入彈窗後方的選取
    function isShown(node) {
      return node.checkVisibility
        ? node.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true, opacityProperty: true, visibilityProperty: true })
        : isVisible(node);
    }

    function containsPoint(rect, x, y) {
      return x >= rect.x && x < rect.x + rect.width && y >= rect.y && y < rect.y + rect.height;
    }

    // showModal 使彈窗以外的元素收不到指標事件，改以座標找出看得到的元素。
    // 其他開啟中的彈窗蓋在一般內容之上，因此優先於一般內容。
    function behindDialog(dialog, x, y) {
      var nodes = document.body.getElementsByTagName('*');
      var found = null;

      for (var i = nodes.length - 1; i >= 0; i--) {
        var node = nodes[i];
        var tag = node.nodeName.toLowerCase();

        if (tag === 'script' || tag === 'style' || dialog.contains(node) || isMarked(node) ||
            node.closest('dialog:not([open])') || !isShown(node)) {
          continue;
        }

        var rect = visibleRect(node);

        if (!rect || !containsPoint(rect, x, y)) {
          continue;
        }

        if (node.closest('dialog[open]')) {
          return node;
        }

        found = found || node;
      }

      return found || document.body;
    }

    // 指標實際指向的元素：點在彈窗外框以外時，事件目標是彈窗本身
    function pointedTarget(event) {
      var target = event.target;

      if (target.nodeName.toLowerCase() !== 'dialog' || !target.open) {
        return target;
      }

      var box = target.getBoundingClientRect();

      return containsPoint(box, event.clientX, event.clientY) ? target : behindDialog(target, event.clientX, event.clientY);
    }

    function onMove(event) {
      var target = event.target;

      if (!target || target.nodeType !== 1 || isMarked(target)) {
        hideMarker();
        return;
      }

      target = pointedTarget(event);

      if (target === document.documentElement || target === document.body) {
        hideMarker();
        return;
      }

      showMarker(target);
    }

    // 編輯狀態下攔截操作事件，只有 click 送出點選內容
    function onBlocked(event) {
      var target = event.target;

      if (!target || target.nodeType !== 1 || isMarked(target)) {
        return;
      }

      event.preventDefault();
      event.stopImmediatePropagation();

      if (event.type !== 'click') {
        return;
      }

      target = pointedTarget(event);

      // 內容以外的空白處屬於 html，改以 body 記錄才有可用的選取器
      if (target === document.documentElement) {
        target = document.body;
      }

      var dialog = target.closest('[data-dialog-id]');

      post('annotate:pick', {
        viewId: readState().viewId,
        dialogId: dialog ? dialog.getAttribute('data-dialog-id') : '',
        pick: describe(target)
      });
    }

    function onKey(event) {
      // 輸入法選字中的 Esc 只取消選字
      if (event.key === 'Escape' && !event.isComposing) {
        event.preventDefault();
        event.stopImmediatePropagation();
        setInspect(false);
        post('annotate:cancel');
      }
    }

    function setInspect(on) {
      if (on === inspect) {
        return;
      }

      inspect = on;
      var method = on ? 'addEventListener' : 'removeEventListener';

      BLOCKED_EVENTS.forEach(function (type) {
        window[method](type, onBlocked, true);
      });
      // 同一目標內移動不觸發 mouseover；捲動內容時則只觸發 mouseover
      window[method]('mouseover', onMove, true);
      window[method]('mousemove', onMove, true);
      window[method]('keydown', onKey, true);

      if (!on) {
        hideMarker();
      }
    }

    window.addEventListener('message', function (event) {
      var message = event.data;

      if (event.source !== window.parent || !message || message.source !== SHELL_SOURCE) {
        return;
      }

      if (message.type === 'shell:state' && typeof message.inspect === 'boolean') {
        setInspect(message.inspect);
        setTracked(Array.isArray(message.items) ? message.items : []);
      } else if (message.type === 'view:show' && typeof message.viewId === 'string') {
        showView(message.viewId);
      }
    });

    window.addEventListener('pointermove', onHoverMove, true);
    window.addEventListener('pointerdown', onPointerDown, true);
    window.addEventListener('pointerup', onPointerUp, true);
    window.addEventListener('pointerout', onPointerOut, true);
    // 觸控開始捲動時觸發，編號會移到別處，不保留原位置
    window.addEventListener('pointercancel', function () {
      queuePointer(null);
    }, true);

    var initial = readState();
    lastState = JSON.stringify(initial);
    post('screen:ready', initial);
    window.setInterval(function () {
      sendState();
    }, POLL_MS);
  }

  // ---------- 圖層資料 ----------

  // 瀏覽器儲存。每次變更都是「重讀、依 id 套用這一筆、寫回」的同步程序；寫入失敗的變更保留下來，下次一併套用。
  function createLayerStore(demo) {
    var scope = demo.idValid ? demo.id : 'path:' + demo.baseUrl;
    var key = 'ui-demo-layers:v1:' + scope;
    var memory = emptyState();
    var unsaved = [];
    var lost = [];
    var status = 'saved';
    var frozen = false;
    var notice = '';

    function emptyState() {
      return { version: 1, currentLayerId: '', layers: [] };
    }

    function storage() {
      try {
        return window.localStorage || null;
      } catch (error) {
        return null;
      }
    }

    function isObject(value) {
      return !!value && typeof value === 'object' && !Array.isArray(value);
    }

    function isStoredNote(note) {
      return isObject(note) && typeof note.id === 'string' && typeof note.no === 'number' && isObject(note.pick);
    }

    function isStoredEntry(entry) {
      return isObject(entry) && isObject(entry.file) && isObject(entry.file.layer) &&
        typeof entry.file.layer.id === 'string' && typeof entry.file.layer.name === 'string' &&
        Array.isArray(entry.file.notes) && entry.file.notes.every(isStoredNote);
    }

    function decode(raw) {
      var value = JSON.parse(raw);

      if (!isObject(value) || !Array.isArray(value.layers) || !value.layers.every(isStoredEntry)) {
        throw new Error('invalid layer state');
      }

      value.currentLayerId = typeof value.currentLayerId === 'string' ? value.currentLayerId : '';
      return value;
    }

    // 回傳儲存區目前內容；讀不到儲存區時回傳 null。
    function readStored() {
      var area = storage();
      var raw;

      if (!area || frozen) {
        return null;
      }

      try {
        raw = area.getItem(key);
      } catch (error) {
        return null;
      }

      if (raw === null) {
        return emptyState();
      }

      try {
        return decode(raw);
      } catch (error) {
        try {
          area.setItem(key + ':broken:' + Date.now(), raw);
          area.removeItem(key);
        } catch (backupError) {
          // 備份失敗時保留原值，之後不再寫入
          frozen = true;
          status = 'blocked';
          notice = '原本儲存的標註內容無法讀取。為避免覆蓋原內容已停止儲存，關閉頁面前請先匯出。';
          return null;
        }

        notice = '原本儲存的標註內容無法讀取，已另存備份並從空白開始。';
        return emptyState();
      }
    }

    // 以儲存區內容為底，補上尚未寫入的變更。補不上的標註移到 lost，由面板詢問使用者
    function rebase() {
      var stored = readStored();

      if (stored) {
        var count = unsaved.length;

        unsaved = unsaved.filter(function (change) {
          if (!change(stored)) {
            return true;
          }

          // 使用者已在本分頁刪除的標註不必詢問
          if (change.kept && findNote(findEntry(memory, change.kept.layerId), change.kept.note.id)) {
            lost.push(change.kept);
          }

          return false;
        });

        if (count > 0 && unsaved.length === 0) {
          status = 'saved';
        }

        memory = stored;
        return true;
      }

      return false;
    }

    function write() {
      var area = storage();

      try {
        if (!area || frozen) {
          throw new Error('storage unavailable');
        }

        area.setItem(key, JSON.stringify(memory));
        status = 'saved';
        return true;
      } catch (error) {
        status = error && error.name === 'QuotaExceededError' ? 'full' : 'blocked';
        return false;
      }
    }

    // change 回傳非空字串代表這次變更沒有套用
    function apply(change) {
      rebase();

      var result = change(memory);

      if (result) {
        return result;
      }

      if (write()) {
        unsaved = [];
      } else {
        unsaved.push(change);
      }

      return '';
    }

    if (!rebase() && !storage()) {
      status = 'blocked';
    }

    return {
      key: key,
      apply: apply,
      reload: rebase,
      state: function () {
        return memory;
      },
      status: function () {
        return status;
      },
      hasUnsaved: function () {
        return unsaved.length > 0;
      },
      takeLost: function () {
        var items = lost;
        lost = [];
        return items;
      },
      takeNotice: function () {
        var text = notice;
        notice = '';
        return text;
      }
    };
  }

  // ---------- 圖層操作（套用在 createLayerStore 的狀態上） ----------

  function randomId() {
    var bytes = [];
    var i;

    if (window.crypto && window.crypto.getRandomValues) {
      var buffer = new window.Uint8Array(6);
      window.crypto.getRandomValues(buffer);
      bytes = Array.prototype.slice.call(buffer);
    } else {
      for (i = 0; i < 6; i++) {
        bytes.push(Math.floor(Math.random() * 256));
      }
    }

    return bytes.map(function (value) {
      return ('0' + value.toString(16)).slice(-2);
    }).join('');
  }

  function findEntry(state, layerId) {
    for (var i = 0; i < state.layers.length; i++) {
      if (state.layers[i].file.layer.id === layerId) {
        return state.layers[i];
      }
    }

    return null;
  }

  function findNote(entry, noteId) {
    var notes = entry ? entry.file.notes : [];

    for (var i = 0; i < notes.length; i++) {
      if (notes[i].id === noteId) {
        return notes[i];
      }
    }

    return null;
  }

  function nextColorIndex(state) {
    var index = 0;

    function used(entry) {
      return entry.colorIndex === index;
    }

    while (state.layers.some(used)) {
      index += 1;
    }

    return index;
  }

  function newEntry(state, demo, layerId, name, createdAt) {
    var entry = {
      file: {
        schema: LAYER_SCHEMA,
        demoId: demo.idValid ? demo.id : '',
        demoTitle: clip(demo.title, TEXT_LIMIT),
        layer: { id: layerId, name: name, createdAt: createdAt, updatedAt: createdAt, nextNo: 1 },
        notes: []
      },
      visible: true,
      colorIndex: nextColorIndex(state)
    };

    state.layers.push(entry);
    return entry;
  }

  function createLayerChange(demo, layerId, name, createdAt) {
    return function (state) {
      if (!findEntry(state, layerId)) {
        newEntry(state, demo, layerId, name, createdAt);
      }

      state.currentLayerId = layerId;
    };
  }

  // 記下變更後的標註內容，之後重新套用失敗時仍可取回
  function keepNote(change, entry, note) {
    change.kept = {
      layerId: entry.file.layer.id,
      layerName: entry.file.layer.name,
      note: JSON.parse(JSON.stringify(note))
    };
  }

  // 沒有目前圖層時自動建立一個。重新套用時沿用第一次的圖層，不受其他分頁切換影響
  function addNoteChange(demo, note, fallbackLayerId) {
    return function change(state) {
      var entry = change.kept
        ? findEntry(state, change.kept.layerId) || newEntry(state, demo, change.kept.layerId, change.kept.layerName, note.createdAt)
        : findEntry(state, state.currentLayerId) || findEntry(state, fallbackLayerId) ||
          newEntry(state, demo, fallbackLayerId, defaultLayerName(state), note.createdAt);

      if (!findEntry(state, state.currentLayerId)) {
        state.currentLayerId = entry.file.layer.id;
      }

      if (findNote(entry, note.id)) {
        return '';
      }

      if (entry.file.notes.length >= NOTE_LIMIT) {
        return 'limit';
      }

      var copy = JSON.parse(JSON.stringify(note));
      copy.no = entry.file.layer.nextNo;
      entry.file.layer.nextNo += 1;
      entry.file.layer.updatedAt = note.createdAt;
      entry.file.notes.push(copy);
      entry.visible = true;
      keepNote(change, entry, copy);
      return '';
    };
  }

  function editNoteChange(layerId, noteId, comment, at) {
    return function change(state) {
      var entry = findEntry(state, layerId);
      var note = findNote(entry, noteId);

      if (!note) {
        return 'missing';
      }

      note.comment = comment;
      note.updatedAt = at;
      entry.file.layer.updatedAt = at;
      keepNote(change, entry, note);
      return '';
    };
  }

  // 重新加入已不在圖層內的標註，保留原編號
  function restoreNoteChange(demo, layerId, layerName, note) {
    return function change(state) {
      var entry = findEntry(state, layerId) || newEntry(state, demo, layerId, layerName, note.createdAt);

      if (!findEntry(state, state.currentLayerId)) {
        state.currentLayerId = layerId;
      }

      var existing = findNote(entry, note.id);

      // 詢問期間標註已回到圖層時，仍寫入保留的意見
      if (existing) {
        existing.comment = note.comment;
        existing.updatedAt = note.updatedAt;
        entry.file.layer.updatedAt = note.updatedAt;
        keepNote(change, entry, existing);
      } else {
        if (entry.file.notes.length >= NOTE_LIMIT) {
          return 'limit';
        }

        var copy = JSON.parse(JSON.stringify(note));

        if (entry.file.notes.some(function (other) { return other.no === copy.no; })) {
          copy.no = entry.file.layer.nextNo;
        }

        entry.file.layer.nextNo = Math.max(entry.file.layer.nextNo, copy.no + 1);
        entry.file.layer.updatedAt = copy.updatedAt;
        entry.file.notes.push(copy);
        keepNote(change, entry, copy);
      }

      return '';
    };
  }

  function removeNotesChange(layerId, noteIds, at) {
    return function (state) {
      var entry = findEntry(state, layerId);

      if (entry) {
        entry.file.notes = entry.file.notes.filter(function (note) {
          return noteIds.indexOf(note.id) < 0;
        });
        entry.file.layer.updatedAt = at;
      }
    };
  }

  function renameLayerChange(layerId, name, at) {
    return function (state) {
      var entry = findEntry(state, layerId);

      if (entry) {
        entry.file.layer.name = name;
        entry.file.layer.updatedAt = at;
      }
    };
  }

  function currentLayerChange(layerId) {
    return function (state) {
      if (findEntry(state, layerId)) {
        state.currentLayerId = layerId;
      }
    };
  }

  function visibleLayerChange(layerId, visible) {
    return function (state) {
      var entry = findEntry(state, layerId);

      if (entry) {
        entry.visible = visible;
      }
    };
  }

  // 切換目前清單；未勾選時一併勾選，使新標註看得到
  function editLayerChange(layerId) {
    return function (state) {
      currentLayerChange(layerId)(state);
      var entry = findEntry(state, layerId);

      if (entry) {
        entry.visible = true;
      }
    };
  }

  // 一次套用全部清單的勾選：layerId 為空字串時全部勾選，否則只勾選這一份
  function showLayersChange(layerId) {
    return function (state) {
      if (layerId && !findEntry(state, layerId)) {
        return;
      }

      state.layers.forEach(function (entry) {
        entry.visible = !layerId || entry.file.layer.id === layerId;
      });
    };
  }

  // 未命名清單的名稱：「清單 N」，已使用時遞增
  function defaultLayerName(state) {
    var index = 1;

    function used(entry) {
      return entry.file.layer.name === '清單 ' + index;
    }

    while (state.layers.some(used)) {
      index += 1;
    }

    return '清單 ' + index;
  }

  function removeLayerChange(layerId) {
    return function (state) {
      state.layers = state.layers.filter(function (entry) {
        return entry.file.layer.id !== layerId;
      });

      if (state.currentLayerId === layerId) {
        state.currentLayerId = '';
      }
    };
  }

  // 同名圖層在名稱後加序號
  function displayNames(state) {
    var counts = {};
    var names = {};

    state.layers.forEach(function (entry) {
      var name = entry.file.layer.name;
      var seen = Object.prototype.hasOwnProperty.call(counts, '=' + name) ? counts['=' + name] + 1 : 1;
      counts['=' + name] = seen;
      names[entry.file.layer.id] = seen > 1 ? name + '（' + seen + '）' : name;
    });

    return names;
  }

  // 清單代號：依清單排列順序取 A 至 Z，之後為 AA、AB。只用於顯示
  function layerCode(index) {
    var code = '';
    var rest = index;

    do {
      code = String.fromCharCode(65 + rest % 26) + code;
      rest = Math.floor(rest / 26) - 1;
    } while (rest >= 0);

    return code;
  }

  // 勾選顯示兩份以上時各清單的代號，以清單 id 為鍵；只顯示一份時為空物件
  function layerCodes(state) {
    var codes = {};
    var checked = state.layers.filter(function (entry) {
      return entry.visible;
    }).length;

    if (checked >= 2) {
      state.layers.forEach(function (entry, index) {
        codes[entry.file.layer.id] = layerCode(index);
      });
    }

    return codes;
  }

  function layerColor(entry) {
    return LAYER_COLORS[(Number(entry.colorIndex) || 0) % LAYER_COLORS.length];
  }

  function clip(value, limit) {
    return String(value === undefined || value === null ? '' : value).slice(0, limit);
  }

  // ---------- 圖層檔驗證 ----------

  var ID_PATTERN = /^[a-z0-9-]{1,64}$/;

  function utf8Length(text) {
    var total = 0;

    for (var i = 0; i < text.length; i++) {
      var code = text.charCodeAt(i);

      if (code < 0x80) {
        total += 1;
      } else if (code < 0x800) {
        total += 2;
      } else if (code >= 0xd800 && code <= 0xdbff) {
        total += 4;
        i += 1;
      } else {
        total += 3;
      }
    }

    return total;
  }

  function isPlainObject(value) {
    return !!value && typeof value === 'object' && !Array.isArray(value);
  }

  // 依白名單欄位重建圖層檔物件；任一欄位不合格時擲出例外，不做部分匯入。
  function rebuildLayerFile(source) {
    function fail(message) {
      throw new Error(message);
    }

    function text(owner, field, limit, where) {
      var value = owner[field];

      if (typeof value !== 'string' || value.length > limit) {
        fail(where + '的「' + field + '」欄位不是文字，或超過 ' + limit + ' 字元。');
      }

      return value;
    }

    function number(owner, field, where) {
      var value = owner[field];

      if (typeof value !== 'number' || !isFinite(value)) {
        fail(where + '的「' + field + '」欄位不是數字。');
      }

      return value;
    }

    // 編號會逐次加一，過大或非整數時會產生重複編號
    function serial(owner, field, where) {
      var value = number(owner, field, where);

      if (value < 1 || value > 1e9 || Math.floor(value) !== value) {
        fail(where + '的「' + field + '」欄位不是有效的編號。');
      }

      return value;
    }

    function identifier(owner, where) {
      // 識別碼當作物件的鍵使用，排除 constructor 這類內建屬性名稱
      if (typeof owner.id !== 'string' || !ID_PATTERN.test(owner.id) || owner.id in {}) {
        fail(where + '的「id」欄位格式不正確。');
      }

      return owner.id;
    }

    if (!isPlainObject(source) || source.schema !== LAYER_SCHEMA) {
      fail('這不是標註檔，或版本不符。');
    }

    var layer = source.layer;

    if (!isPlainObject(layer)) {
      fail('缺少清單資訊（layer）。');
    }

    if (!Array.isArray(source.notes)) {
      fail('缺少標註內容（notes）。');
    }

    if (source.notes.length > NOTE_LIMIT) {
      fail('標註超過 ' + NOTE_LIMIT + ' 筆。');
    }

    var file = {
      schema: LAYER_SCHEMA,
      demoId: text(source, 'demoId', TEXT_LIMIT, '標註檔'),
      demoTitle: text(source, 'demoTitle', TEXT_LIMIT, '標註檔'),
      layer: {
        id: identifier(layer, '清單'),
        name: text(layer, 'name', NAME_LIMIT, '清單'),
        createdAt: text(layer, 'createdAt', TEXT_LIMIT, '清單'),
        updatedAt: text(layer, 'updatedAt', TEXT_LIMIT, '清單'),
        nextNo: serial(layer, 'nextNo', '清單')
      },
      notes: []
    };
    var ids = {};
    var numbers = {};

    source.notes.forEach(function (item, index) {
      var where = '第 ' + (index + 1) + ' 筆標註';

      if (!isPlainObject(item) || !isPlainObject(item.pick)) {
        fail(where + '缺少元素資訊（pick）。');
      }

      var pick = item.pick;

      if (!isPlainObject(pick.rect) || !isPlainObject(pick.styles)) {
        fail(where + '缺少位置或樣式（rect、styles）。');
      }

      var note = {
        id: identifier(item, where),
        no: serial(item, 'no', where),
        createdAt: text(item, 'createdAt', TEXT_LIMIT, where),
        updatedAt: text(item, 'updatedAt', TEXT_LIMIT, where),
        screenId: text(item, 'screenId', TEXT_LIMIT, where),
        screenName: text(item, 'screenName', TEXT_LIMIT, where),
        viewId: text(item, 'viewId', TEXT_LIMIT, where),
        viewName: text(item, 'viewName', TEXT_LIMIT, where),
        dialogId: text(item, 'dialogId', TEXT_LIMIT, where),
        dialogName: text(item, 'dialogName', TEXT_LIMIT, where),
        previewText: text(item, 'previewText', TEXT_LIMIT, where),
        pick: {
          selector: text(pick, 'selector', SELECTOR_LIMIT, where),
          testId: text(pick, 'testId', TEXT_LIMIT, where),
          tagName: text(pick, 'tagName', TEXT_LIMIT, where),
          text: text(pick, 'text', TEXT_LIMIT, where),
          rect: {},
          styles: {}
        },
        comment: text(item, 'comment', COMMENT_LIMIT, where)
      };

      RECT_KEYS.forEach(function (key) {
        note.pick.rect[key] = number(pick.rect, key, where);
      });
      STYLE_KEYS.forEach(function (key) {
        note.pick.styles[key] = Object.prototype.hasOwnProperty.call(pick.styles, key)
          ? text(pick.styles, key, TEXT_LIMIT, where) : '';
      });

      if (ids['=' + note.id]) {
        fail(where + '的「id」欄位與前面的標註重複。');
      }

      if (numbers['=' + note.no]) {
        fail(where + '的「no」欄位與前面的標註重複。');
      }

      ids['=' + note.id] = true;
      numbers['=' + note.no] = true;
      if (note.no >= 1e9) {
        fail(where + '的「no」欄位不是有效的編號。');
      }

      file.layer.nextNo = Math.max(file.layer.nextNo, note.no + 1);
      file.notes.push(note);
    });

    return file;
  }

  // 回傳 { ok, value, error }，不存取 DOM 與儲存區
  function parseLayerFile(content) {
    var source;

    if (typeof content !== 'string' || utf8Length(content) > FILE_LIMIT) {
      return { ok: false, value: null, error: '檔案超過 2 MiB。' };
    }

    try {
      source = JSON.parse(content);
    } catch (error) {
      return { ok: false, value: null, error: '檔案內容不是 JSON。' };
    }

    try {
      return { ok: true, value: rebuildLayerFile(source), error: '' };
    } catch (error) {
      return { ok: false, value: null, error: error.message };
    }
  }

  // 匯入的圖層：同 id 時只在指定取代時覆蓋，取代後沿用原顏色
  function importLayerChange(file, replace) {
    return function (state) {
      var entry = findEntry(state, file.layer.id);
      var copy = JSON.parse(JSON.stringify(file));

      if (!entry) {
        state.layers.push({ file: copy, visible: true, colorIndex: nextColorIndex(state) });
      } else if (replace) {
        entry.file = copy;
        entry.visible = true;
      }
    };
  }

  function layerFileName(file) {
    var name = file.layer.name.replace(/[\\/:*?"<>|\u0000-\u001f]/g, '').replace(/[. ]+$/, '');

    return (name || 'layer') + '-' + file.layer.id.slice(0, 6) + '.json';
  }

  // 檔名取清單名稱與識別碼，避開 Windows 不允許的字元與保留名稱
  function folderFileName(file) {
    var name = layerFileName(file);

    return /^(con|prn|aux|nul|com\d|lpt\d)([ .]|$)/i.test(name) ? '_' + name : name;
  }

  // 32 位元 FNV-1a 加字元數，只用於偵測檔案變動
  function textHash(text) {
    var hash = 0x811c9dc5;

    for (var i = 0; i < text.length; i++) {
      hash ^= text.charCodeAt(i);
      hash = Math.imul(hash, 0x01000193);
    }

    return (hash >>> 0).toString(16) + ':' + text.length;
  }

  // 把標註清單寫到連接資料夾的 annotations/。寫入依序執行，期間的變更合併到下一輪
  function createFolderSync(shell, demo, store, hooks) {
    var DIR = 'annotations';
    var key = 'ui-demo-sync:v1:' + (demo.idValid ? demo.id : '') + ':' + demo.baseUrl;
    var chain = Promise.resolve();
    var scheduled = false;
    var halted = false;
    var session = 0;
    var state = empty();
    // 改名後尚未刪除的舊檔，重新連接後仍須處理
    var leftovers = [];
    // 瀏覽器空間不足而無法保存的同步紀錄，只在本頁有效
    var unsaved = {};
    // 舊紀錄移除失敗，離開頁面前再試一次
    var outdated = false;

    window.addEventListener('pagehide', function () {
      if (outdated) {
        removeRecords();
      }
    });

    function removeRecords() {
      try {
        window.localStorage.removeItem(key);
        outdated = false;
      } catch (error) {
        outdated = true;
      }
    }

    function empty() {
      // seen：已同步的內容；checked：唯讀清單已檢查過缺檔；dirty：編輯中清單尚待寫入；created：本頁建立的檔名
      // accepted：使用者同意覆寫的檔案內容，只用於下一次寫入；copies：各清單掃描到的檔名
      return { seen: {}, checked: {}, dirty: {}, created: {}, found: {}, bad: [], conflicts: {}, accepted: {}, copies: {} };
    }

    function records() {
      var value = null;

      try {
        value = JSON.parse(window.localStorage.getItem(key) || '{}');
      } catch (error) {
        value = null;
      }

      value = value && typeof value === 'object' ? value : {};
      // 舊的共用紀錄已移除，仍讀得到時是另一個分頁後來寫入的，以它為準
      Object.keys(unsaved).forEach(function (layerId) {
        if (outdated || !value[layerId]) {
          value[layerId] = unsaved[layerId];
        }
      });
      return value;
    }

    // content 為 null 時只保留檔名，之後任何內容都不視為已同步
    function remember(layerId, name, content) {
      var all = records();
      all[layerId] = { name: name, hash: content === null ? '' : textHash(content) };

      try {
        window.localStorage.setItem(key, JSON.stringify(all));
        unsaved = {};
        outdated = false;
      } catch (error) {
        // 空間不足時只在本頁保留，並移除已過時的紀錄；重新整理後的連接改由使用者選擇
        unsaved[layerId] = all[layerId];
        removeRecords();
      }
    }

    function directory(create) {
      return shell.getFolder().getDirectoryHandle(DIR, { create: !!create });
    }

    function missingAsNull(error) {
      if (error && error.name === 'NotFoundError') {
        // 資料夾本身不在時仍要回報失敗
        return shell.getFolder().getFileHandle('demo-data.js').then(function () {
          return null;
        });
      }

      throw error;
    }

    // 檔案不存在時回傳 null
    function read(name) {
      return directory(false).then(function (dir) {
        return dir.getFileHandle(name);
      }).then(function (handle) {
        return handle.getFile();
      }).then(function (file) {
        return file.text();
      }).catch(missingAsNull);
    }

    function write(name, content) {
      return directory(true).then(function (dir) {
        return dir.getFileHandle(name, { create: true });
      }).then(function (handle) {
        return handle.createWritable();
      }).then(function (stream) {
        return stream.write(content).then(function () {
          return stream.close();
        });
      });
    }

    function parse(content) {
      return parseLayerFile(String(content).replace(/^\uFEFF/, ''));
    }

    function syncLayer(layerId) {
      var entry = findEntry(store.state(), layerId);

      if (!entry || state.conflicts[layerId]) {
        return null;
      }

      var content = JSON.stringify(entry.file, null, 2);

      if (state.seen[layerId] === content) {
        return null;
      }

      var writable = store.state().currentLayerId === layerId || state.dirty[layerId];
      var record = records()[layerId];
      // 連接後第一次以資料夾內掃描到的檔名為準，之後以各分頁共用的紀錄為準
      var found = state.found[layerId] && state.found[layerId].name;
      var name = (!state.checked[layerId] && found) || (record && record.name) || found || folderFileName(entry.file);

      if (!writable && state.checked[layerId]) {
        return null;
      }

      // 同意覆寫只算一次，沒有寫成就重新詢問
      var accepted = state.accepted[layerId];
      delete state.accepted[layerId];

      return read(name).then(function (existing) {
        var other = existing === null ? null : parse(existing);

        // 檔名已被另一份清單使用時改用完整識別碼，不視為衝突
        if (other && other.ok && other.value.layer.id !== layerId) {
          var full = folderFileName(entry.file).replace(/-[^-]*\.json$/, '-' + layerId.replace(/[\\\/:*?"<>|]/g, '') + '.json');

          if (full !== name) {
            name = full;
            return read(name).then(compare);
          }
        }

        return compare(existing);
      });

      function isOutdated(existing) {
        var result = parse(existing);

        return !!record && record.hash === textHash(existing) && result.ok &&
          result.value.layer.id === layerId && JSON.stringify(result.value, null, 2) !== content;
      }

      function compare(existing) {
        var first = !state.checked[layerId];

        // 唯讀清單只補寫缺少的檔案；檔案仍是本瀏覽器上次同步的內容時，才更新連接前的修改
        if (!writable && (!first || existing !== null && !isOutdated(existing))) {
          state.checked[layerId] = true;
          return null;
        }

        // 寫入成功前保留標記，失敗後重試才會再寫
        state.checked[layerId] = true;
        state.dirty[layerId] = true;

        if (existing !== null && existing !== content && existing !== accepted && !(record && record.hash === textHash(existing))) {
          var result = parse(existing);
          state.conflicts[layerId] = { name: name, content: existing, usable: result.ok && result.value.layer.id === layerId };
          // 舊紀錄從此失效，寫入成功或採用資料夾內容前只認使用者當下的同意
          remember(layerId, name, null);
          hooks.conflict();
          return null;
        }

        var wanted = folderFileName(entry.file);
        // 只有本頁建立的檔案才改名；大小寫不同在 Windows 是同一個檔案
        var rename = wanted !== name && state.created[layerId] === name && wanted.toLowerCase() !== name.toLowerCase();

        function done(target) {
          var latest = findEntry(store.state(), layerId);
          state.seen[layerId] = content;

          // 寫入期間又有變更時保留標記
          if (!latest || JSON.stringify(latest.file, null, 2) === content) {
            delete state.dirty[layerId];
          }

          remember(layerId, target, content);
        }

        if (!rename && existing === content) {
          done(name);
          return null;
        }

        var target = rename ? wanted : name;

        return (rename ? read(wanted) : Promise.resolve(existing)).then(function (occupied) {
          if (rename && occupied !== null) {
            target = name;
            rename = false;
          }

          return write(target, content).then(function () {
            if (rename || existing === null) {
              state.created[layerId] = target;
            }

            if (rename) {
              leftovers.push({ folder: shell.getFolder(), name: name, content: existing });
            }

            state.found[layerId] = { name: target };
            done(target);
            return removeLeftovers();
          });
        });
      }
    }

    // 只刪除同一個資料夾內，內容仍與本頁寫入時相同的舊檔
    function removeLeftovers() {
      if (leftovers.length === 0) {
        return Promise.resolve();
      }

      var item = leftovers[0];

      return shell.getFolder().isSameEntry(item.folder).then(function (same) {
        return same ? read(item.name) : null;
      }).then(function (existing) {
        return existing !== null && existing === item.content ? directory(false).then(function (dir) {
          return dir.removeEntry(item.name);
        }) : null;
      }).then(function () {
        leftovers.shift();
        return removeLeftovers();
      });
    }

    function syncAll() {
      return store.state().layers.reduce(function (previous, entry) {
        return previous.then(function () {
          return syncLayer(entry.file.layer.id);
        });
      }, removeLeftovers());
    }

    function fail(error) {
      halted = true;
      shell.setFolderError('無法寫入資料夾，標註仍存在瀏覽器。', function () {
        halted = false;
        schedule();
      }, error);
    }

    function enqueue(task) {
      var current = session;

      chain = chain.then(function () {
        if (current !== session || !shell.getFolder()) {
          return null;
        }

        // 同一瀏覽器的多個分頁不同時寫入
        return window.navigator.locks ? window.navigator.locks.request(key, task) : task();
      }).catch(fail);
      return chain;
    }

    // 切換清單前尚未寫完的變更仍要寫入，因此在變更當下記下編輯中清單
    function markCurrent() {
      var layerId = store.state().currentLayerId;
      var entry = findEntry(store.state(), layerId);

      if (entry && state.seen[layerId] !== JSON.stringify(entry.file, null, 2)) {
        state.dirty[layerId] = true;
      }
    }

    function schedule() {
      if (shell.getFolder()) {
        markCurrent();
      }

      if (!shell.getFolder() || scheduled || halted) {
        return;
      }

      scheduled = true;
      enqueue(function () {
        scheduled = false;
        return halted ? null : syncAll();
      });
    }

    // 讀出 annotations/ 內的標註檔，不自動載入
    function scan() {
      return directory(false).then(function (dir) {
        var iterator = dir.values();

        function next() {
          return iterator.next().then(function (step) {
            if (step.done) {
              return null;
            }

            var handle = step.value;

            if (handle.kind !== 'file' || !/\.json$/i.test(handle.name)) {
              return next();
            }

            return handle.getFile().then(function (file) {
              return file.text();
            }).then(function (content) {
              var result = parse(content);

              if (result.ok) {
                var id = result.value.layer.id;
                state.copies[id] = (state.copies[id] || []).concat(handle.name);
              }

              if (!result.ok) {
                state.bad.push(handle.name);
              } else if (!state.found[result.value.layer.id] ||
                  records()[result.value.layer.id] && records()[result.value.layer.id].name === handle.name) {
                state.found[result.value.layer.id] = { name: handle.name, file: result.value, content: content };
              }

              return next();
            });
          });
        }

        return next();
      }).catch(missingAsNull);
    }

    return {
      schedule: schedule,
      // 變更不是編輯中的清單時，標記為待寫入
      touch: function (layerId) {
        state.dirty[layerId] = true;
      },
      connect: function () {
        session += 1;
        halted = false;
        scheduled = false;
        state = empty();
        enqueue(function () {
          return scan().then(function () {
            hooks.changed();
            return syncAll();
          });
        });
      },
      unloaded: function () {
        return Object.keys(state.found).filter(function (layerId) {
          return state.found[layerId].file && !findEntry(store.state(), layerId);
        }).map(function (layerId) {
          return { id: layerId, name: state.found[layerId].name, file: state.found[layerId].file };
        });
      },
      bad: function () {
        return state.bad;
      },
      // 同一份清單有兩個以上的檔案，例如改名後舊檔沒有刪除
      copies: function () {
        return Object.keys(state.copies).filter(function (layerId) {
          return state.copies[layerId].length > 1;
        }).map(function (layerId) {
          return { used: state.found[layerId].name, names: state.copies[layerId] };
        });
      },
      conflicts: function () {
        return Object.keys(state.conflicts).filter(function (layerId) {
          return !!findEntry(store.state(), layerId);
        }).map(function (layerId) {
          var conflict = state.conflicts[layerId];
          return { id: layerId, name: conflict.name, usable: conflict.usable, empty: conflict.content === '' };
        });
      },
      // 回傳資料夾版本供呼叫端套用；之後以它為比對基準
      adopt: function (layerId) {
        var conflict = state.conflicts[layerId];
        var file = parse(conflict.content).value;

        delete state.conflicts[layerId];
        state.dirty[layerId] = true;
        remember(layerId, conflict.name, conflict.content);
        return file;
      },
      overwrite: function (layerId) {
        var conflict = state.conflicts[layerId];

        delete state.conflicts[layerId];
        delete state.seen[layerId];
        state.dirty[layerId] = true;
        state.found[layerId] = { name: conflict.name };
        state.accepted[layerId] = conflict.content;
        schedule();
      },
      loaded: function (layerId) {
        var found = state.found[layerId];

        state.checked[layerId] = true;
        remember(layerId, found.name, found.content);
      }
    };
  }

  // ---------- 外框端 ----------

  function createShell() {
    var shell = window.DemoShell;
    var modeButtons = {
      off: document.getElementById('annotateOff'),
      view: document.getElementById('annotateView'),
      edit: document.getElementById('annotateEdit')
    };
    var notesPanel = document.getElementById('panelNotes');
    var notesTab = document.getElementById('tabNotes');

    if (!shell || !modeButtons.off || !modeButtons.view || !modeButtons.edit || !notesPanel || !notesTab) {
      return;
    }

    var demo = shell.getDemo();
    var store = createLayerStore(demo);
    var folder = createFolderSync(shell, demo, store, {
      // 衝突需要使用者決定，展開面板讓詢問看得到
      conflict: function () {
        revealPanel();
        render();
      },
      changed: function () {
        render();
      }
    });
    // 'off' 關閉、'view' 檢視、'edit' 編輯。「標註」分頁顯示時不會是 'off'
    var mode = 'off';
    // 說明文字編輯中時，標註只能檢視
    var textEditing = false;
    // 上一次按下會收起區塊的按鈕的時間，用於忽略連按
    var collapsedAt = 0;
    var pending = null;
    // 已不在圖層內、等使用者決定是否重新加入的標註，逐筆詢問
    var restoreQueue = [];
    var missing = {};
    // 標註列表的列，含清單小標題（鍵為 group: 開頭）與標註列
    var noteRows = {};
    // 清單選擇區的列，以清單 id 為鍵；改名輸入與「更多」的展開狀態掛在列上
    var listRows = {};
    var ui = {};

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
      var button = addText(parent, 'button', text, 'shell-btn');
      button.type = 'button';
      button.addEventListener('click', handler);
      return button;
    }

    function addBox(parent, className) {
      var node = document.createElement('div');

      if (className) {
        node.className = className;
      }

      parent.appendChild(node);
      return node;
    }

    function addInput(parent, tag, label, limit) {
      var input = document.createElement(tag);
      input.className = 'shell-inspect-input';
      input.setAttribute('aria-label', label);
      if (limit) {
        input.maxLength = limit;
      }

      parent.appendChild(input);
      return input;
    }

    function setMessage(text) {
      ui.message.textContent = text || '';
      ui.message.hidden = !text;
    }

    function now() {
      return new Date().toISOString();
    }

    function apply(change) {
      var result = store.apply(change);
      render();
      return result;
    }

    // 面板只建立一次，之後各區塊分別更新，避免遺失輸入中的文字與焦點
    function buildPanel() {
      var body = addBox(notesPanel, 'shell-inspect-panel');
      ui.body = body;
      // 輸入區或確認區收起後，下方按鈕會移到游標位置，連按的後續點擊不應觸發它們
      body.addEventListener('click', function (event) {
        if (Date.now() - collapsedAt < REPEAT_CLICK_MS) {
          event.preventDefault();
          event.stopPropagation();
        }
      }, true);
      ui.status = addText(body, 'p', '', 'shell-inspect-status');
      ui.status.setAttribute('role', 'status');
      ui.viewHint = addText(body, 'p', VIEW_HINT, 'shell-inspect-view');
      ui.message = addText(body, 'p', '', 'shell-inspect-message');
      ui.message.setAttribute('role', 'status');
      ui.message.hidden = true;
      ui.folder = addBox(body, 'shell-folder-notices');
      ui.confirm = addBox(body, 'shell-inspect-confirm');
      ui.confirm.hidden = true;

      ui.input = addBox(body);
      ui.input.hidden = true;
      ui.pickInfo = addBox(ui.input);
      ui.target = addText(ui.input, 'p', '', 'shell-inspect-line');
      ui.comment = addInput(ui.input, 'textarea', '修改意見', COMMENT_LIMIT);
      ui.comment.rows = 3;
      ui.comment.placeholder = '修改意見';
      addButton(addBox(ui.input, 'shell-inspect-actions'), '加入清單', addPending);

      var listHead = addBox(body, 'shell-inspect-listhead');
      ui.listHeading = addText(listHead, 'p', '標註清單', 'shell-inspect-subheading');
      ui.copy = addButton(listHead, '複製給 AI 修改', function () {
        var prompt = buildPrompt();
        copyText(prompt.text, prompt.summary);
      });
      ui.copyHint = addText(body, 'p', '沒有可複製的標註。', 'shell-inspect-line shell-inspect-styles');

      ui.manual = addBox(body);
      ui.manual.hidden = true;
      addText(ui.manual, 'p', '請按 Ctrl+C 複製', 'shell-inspect-message');
      ui.manualText = addInput(ui.manual, 'textarea', '要複製的內容');
      ui.manualText.rows = 8;
      ui.manualText.readOnly = true;

      buildChooser(body);

      ui.empty = addText(body, 'p', '', 'shell-inspect-line');
      ui.unchecked = addText(body, 'p', '', 'shell-inspect-line');
      ui.notes = document.createElement('ul');
      ui.notes.className = 'shell-note-list';
      body.appendChild(ui.notes);
    }

    // 在原位展開的名稱輸入欄。Enter 確認、Esc 只取消輸入；輸入法選字中的按鍵不處理
    function createNameForm(parent, label, confirmLabel, onConfirm, onCancel) {
      var form = { node: addBox(parent, 'shell-layer-form') };
      form.node.hidden = true;
      form.input = addInput(form.node, 'input', label, NAME_LIMIT);
      form.input.type = 'text';
      form.input.placeholder = '例如：王小明 第一次';
      form.error = addText(form.node, 'p', '請輸入清單名稱', 'shell-inspect-message');
      form.error.setAttribute('role', 'alert');
      form.error.hidden = true;
      var actions = addBox(form.node, 'shell-inspect-actions');

      function confirm() {
        var name = clip(form.input.value.trim(), NAME_LIMIT);

        if (!name) {
          form.error.hidden = false;
          form.input.focus();
          return;
        }

        // 輸入欄收起後下方內容上移
        collapsedAt = Date.now();
        onConfirm(name);
      }

      addButton(actions, confirmLabel, confirm);
      addButton(actions, '取消', function () {
        collapsedAt = Date.now();
        onCancel();
      });
      form.input.addEventListener('input', function () {
        form.error.hidden = true;
      });
      form.node.addEventListener('keydown', function (event) {
        if (event.isComposing || event.keyCode === 229) {
          return;
        }

        if (event.key === 'Escape') {
          event.preventDefault();
          event.stopPropagation();
          collapsedAt = Date.now();
          onCancel();
        } else if (event.key === 'Enter' && event.target === form.input) {
          event.preventDefault();
          confirm();
        }
      });
      return form;
    }

    function openNameForm(form, value) {
      form.node.hidden = false;
      form.error.hidden = true;
      form.input.value = value;
      form.node.scrollIntoView({ block: 'nearest' });
      form.input.focus();
      form.input.select();
    }

    function closeNewForm() {
      ui.newForm.node.hidden = true;
      ui.newForm.input.value = '';
    }

    function buildChooser(body) {
      var chooser = addBox(body, 'shell-layer-chooser');
      ui.chooser = chooser;

      ui.pickHint = addText(chooser, 'p', '按「切到這份」選擇要編輯的清單，或直接加入標註建立新的清單。', 'shell-inspect-line shell-inspect-styles');
      ui.editHint = addText(chooser, 'p', '新標註加到「編輯中」的清單，也只有這份可以修改', 'shell-inspect-line shell-inspect-styles');
      ui.filterHint = addText(chooser, 'p', '勾選要顯示的清單', 'shell-inspect-line shell-inspect-styles');
      ui.lists = document.createElement('ul');
      ui.lists.className = 'shell-layer-list';
      chooser.appendChild(ui.lists);

      var footer = addBox(chooser, 'shell-inspect-actions shell-layer-footer');
      ui.addLayer = addButton(footer, '新增清單', function () {
        if (ui.newForm.node.hidden) {
          openNameForm(ui.newForm, '');
        } else {
          ui.newForm.input.focus();
        }
      });
      ui.importButton = addButton(footer, '匯入', function () {
        ui.file.click();
      });
      // 放在最後，出現或消失時其他按鈕不移位
      ui.showAll = addButton(footer, '全部顯示', function () {
        apply(showLayersChange(''));
        ui.importButton.focus();
      });
      // 檢視狀態沒有「新增清單」按鈕，焦點改放到「匯入」
      function refocusFooter() {
        (ui.addLayer.hidden ? ui.importButton : ui.addLayer).focus();
      }

      ui.newForm = createNameForm(chooser, '新清單的名稱', '建立', function (name) {
        closeNewForm();
        apply(createLayerChange(demo, randomId(), name, now()));
        refocusFooter();
      }, function () {
        closeNewForm();
        refocusFooter();
      });
      ui.file = document.createElement('input');
      ui.file.type = 'file';
      ui.file.accept = '.json,application/json';
      ui.file.hidden = true;
      ui.file.addEventListener('change', readImport);
      chooser.appendChild(ui.file);
    }

    // 展開面板並切到「標註」分頁；此時至少是檢視狀態
    function revealPanel() {
      shell.showNotes();

      if (mode === 'off') {
        mode = 'view';
      }
    }

    function openPanel() {
      revealPanel();
      render();
    }

    // 關閉標註時收起只在本次操作有意義的內容
    function clearTransient() {
      ask(null);
      setMessage('');
      ui.manual.hidden = true;
    }

    // 離開編輯前收尾：取消只屬於編輯狀態的確認；沒有輸入內容的點選與名稱欄收起，有內容的保留
    function leaveEdit() {
      if (mode === 'edit') {
        discardEmptyNames();
      }

      if (ui.confirmEditOnly) {
        ask(null);
      }

      discardEmptyPending();

      if (mode === 'edit') {
        mode = 'view';
        shell.setInspect(false);
      }
    }

    function discardEmptyNames() {
      if (!ui.newForm.input.value.trim()) {
        closeNewForm();
      }

      Object.keys(listRows).forEach(function (key) {
        var row = listRows[key];
        var name = row.form.input.value.trim();

        if (row.renaming && (!name || name === row.rawName)) {
          row.renaming = false;
        }
      });
    }

    function setMode(next) {
      if (next === 'edit') {
        if (textEditing || !shell.getContext()) {
          return;
        }

        mode = next;
        shell.setInspect(true);
        openPanel();
        return;
      }

      leaveEdit();
      mode = next;

      // 編號只有數字，內容列在面板，因此檢視時一併開啟
      if (next === 'off') {
        clearTransient();
        shell.showInfo();
      } else {
        revealPanel();
      }

      render();
    }

    // 面板內確認；options 為 [{ label, run }]，另附「取消」。editOnly 的確認在離開編輯時取消
    function ask(text, options, cancelLabel, onCancel, editOnly) {
      while (ui.confirm.firstChild) {
        ui.confirm.removeChild(ui.confirm.firstChild);
      }

      ui.confirm.hidden = !text;
      ui.confirmEditOnly = !!text && !!editOnly;

      if (!text) {
        return;
      }

      addText(ui.confirm, 'p', text, 'shell-inspect-line');
      var actions = addBox(ui.confirm, 'shell-inspect-actions');
      options.forEach(function (option) {
        addButton(actions, option.label, function () {
          collapsedAt = Date.now();
          ask(null);
          option.run();
          render();
        });
      });
      var cancel = addButton(actions, cancelLabel || '取消', function () {
        collapsedAt = Date.now();
        ask(null);

        if (onCancel) {
          onCancel();
        }

        render();
      });
      ui.confirm.scrollIntoView({ block: 'nearest' });
      cancel.focus();
    }

    function discardPending() {
      pending = null;
      ui.input.hidden = true;
      ui.comment.value = '';
    }

    // 尚未加入清單的文字保留到加入為止（重新整理頁面除外）；沒有文字時捨棄點選
    function discardEmptyPending() {
      if (!ui.comment.value.trim()) {
        discardPending();
      }
    }

    function showPending() {
      var pick = pending.pick;
      var opened = ui.pickInfo.querySelector('details[open]') !== null;

      while (ui.pickInfo.firstChild) {
        ui.pickInfo.removeChild(ui.pickInfo.firstChild);
      }

      var rect = pick.rect || {};
      var styles = pick.styles || {};

      addText(ui.pickInfo, 'p', '畫面：' + locationText(pending), 'shell-inspect-line');
      addText(ui.pickInfo, 'p', '選取的元素：' + (pick.text ? '「' + pick.text + '」' : '沒有文字的 ' + pick.tagName), 'shell-inspect-line');

      var details = document.createElement('details');
      details.className = 'shell-inspect-details';
      details.open = opened;
      ui.pickInfo.appendChild(details);
      addText(details, 'summary', '技術細節', 'shell-inspect-styles');
      addText(details, 'p', '元素：' + pick.selector, 'shell-inspect-line');
      addText(details, 'p', '標籤：' + pick.tagName + (pick.testId ? '，data-testid：' + pick.testId : '') + (pick.text ? '，文字：' + pick.text : ''), 'shell-inspect-line');
      addText(details, 'p', '位置：x=' + rect.x + ', y=' + rect.y + ', w=' + rect.width + ', h=' + rect.height, 'shell-inspect-line');
      addText(details, 'p', '樣式：' + STYLE_KEYS.map(function (key) {
        return key + '=' + (styles[key] === undefined ? '' : styles[key]);
      }).join('; '), 'shell-inspect-line shell-inspect-styles');
      ui.input.hidden = false;
    }

    function copyPick(pick) {
      var rect = pick.rect || {};
      var styles = pick.styles || {};
      var copy = {
        selector: clip(pick.selector, SELECTOR_LIMIT),
        testId: clip(pick.testId, TEXT_LIMIT),
        tagName: clip(pick.tagName, TEXT_LIMIT),
        text: clip(pick.text, TEXT_LIMIT),
        rect: {},
        styles: {}
      };

      RECT_KEYS.forEach(function (key) {
        copy.rect[key] = Number(rect[key]) || 0;
      });
      STYLE_KEYS.forEach(function (key) {
        copy.styles[key] = clip(styles[key], TEXT_LIMIT);
      });

      return copy;
    }

    function addPending() {
      if (!pending) {
        return;
      }

      var size = pending.preview;
      var at = now();
      var note = {
        id: randomId(),
        no: 0,
        createdAt: at,
        updatedAt: at,
        screenId: clip(pending.screenId, TEXT_LIMIT),
        screenName: clip(pending.screenName, TEXT_LIMIT),
        viewId: clip(pending.viewId, TEXT_LIMIT),
        viewName: clip(pending.viewName, TEXT_LIMIT),
        dialogId: clip(pending.dialogId, TEXT_LIMIT),
        dialogName: clip(pending.dialogName, TEXT_LIMIT),
        previewText: size.width + ' × ' + size.height + '，縮放 ' + Math.round(size.scale * 100) + '%',
        pick: copyPick(pending.pick),
        comment: clip(ui.comment.value.trim(), COMMENT_LIMIT)
      };
      var result = store.apply(addNoteChange(demo, note, randomId()));

      if (result === 'limit') {
        setMessage('這份清單已有 ' + NOTE_LIMIT + ' 筆標註，請' + (mode === 'edit' ? '' : '切到「編輯」，') + '新增清單後再加入。');
      } else {
        var context = shell.getContext();
        // 編號只在記錄的位置顯示，目前位置不同時說明去處
        var elsewhere = !context || context.screenId !== note.screenId || context.viewId !== note.viewId ||
          (!!note.dialogId && context.dialogId !== note.dialogId);

        discardPending();
        collapsedAt = Date.now();
        setMessage(elsewhere ? '已加入清單，編號顯示在「' + locationText(note) + '」。' : '已加入清單。');
      }

      render();
    }

    function exportLayer(layerId) {
      var entry = findEntry(store.state(), layerId);

      if (!entry) {
        return;
      }

      var content = JSON.stringify(entry.file, null, 2);

      if (utf8Length(content) > FILE_LIMIT) {
        showMessage('匯出的檔案超過 2 MiB，將無法匯入。請刪減標註後再匯出。');
      }

      var url = window.URL.createObjectURL(new window.Blob([content], { type: 'application/json' }));
      var link = document.createElement('a');
      link.href = url;
      link.download = layerFileName(entry.file);
      document.body.appendChild(link);
      link.click();
      document.body.removeChild(link);
      window.setTimeout(function () {
        window.URL.revokeObjectURL(url);
      }, 1000);
    }

    function readImport() {
      var file = ui.file.files && ui.file.files[0];

      // 清空後同一個檔案可以再次選取
      ui.file.value = '';

      if (!file) {
        return;
      }

      function failed(text) {
        ui.importButton.disabled = false;
        showMessage(text);
      }

      if (file.size > FILE_LIMIT) {
        failed('無法匯入：檔案超過 2 MiB。');
        return;
      }

      var reader = new window.FileReader();
      ui.importButton.disabled = true;
      reader.onload = function () {
        // 讀檔期間可能已收合面板或切到另一分頁，結果與詢問需要看得到
        revealPanel();
        render();
        var result = parseLayerFile(String(reader.result).replace(/^\uFEFF/, ''));

        ui.importButton.disabled = false;

        if (result.ok) {
          checkSource(result.value);
        } else {
          failed('無法匯入：' + result.error);
        }
      };
      reader.onerror = function () {
        revealPanel();
        render();
        failed('無法讀取檔案，請重新選取。');
      };
      reader.readAsText(file);
    }

    function showMessage(text) {
      setMessage(text);
      ui.message.scrollIntoView({ block: 'nearest' });
    }

    // 來自其他 Demo 時先詢問，載入後改寫為目前的識別碼
    function checkSource(file) {
      function accept() {
        file.demoId = demo.idValid ? demo.id : '';
        file.demoTitle = clip(demo.title, TEXT_LIMIT);
        checkDuplicate(file);
      }

      if (demo.idValid && file.demoId && file.demoId !== demo.id) {
        ask('這個標註檔來自另一個 Demo「' + file.demoTitle + '」。', [{ label: '仍要載入', run: accept }]);
        return;
      }

      accept();
    }

    function finishImport(file, replace) {
      apply(importLayerChange(file, replace));
      showMessage('已匯入清單「' + file.layer.name + '」。');
    }

    function checkDuplicate(file) {
      var entry = findEntry(store.state(), file.layer.id);

      if (!entry) {
        finishImport(file, false);
        return;
      }

      var current = parseLayerFile(JSON.stringify(entry.file));
      var same = current.ok && JSON.stringify(current.value.notes) === JSON.stringify(file.notes) &&
        current.value.layer.name === file.layer.name;

      if (same) {
        showMessage('這份清單已經匯入。');
        return;
      }

      ask('已匯入過同一份清單「' + entry.file.layer.name + '」，但內容不同。', [{
        label: '取代',
        run: function () {
          finishImport(file, true);
        }
      }, {
        label: '另存為新的清單',
        run: function () {
          var copy = JSON.parse(JSON.stringify(file));
          copy.layer.id = randomId();
          copy.layer.name = clip(copy.layer.name, NAME_LIMIT - 4) + '（匯入）';
          finishImport(copy, false);
        }
      }]);
    }

    function askClear(layerId) {
      var entry = findEntry(store.state(), layerId);

      if (!entry) {
        return;
      }

      var ids = entry.file.notes.map(function (note) {
        return note.id;
      });

      ask('確定清除「' + displayNames(store.state())[layerId] + '」的全部標註（' + ids.length + ' 筆）？清單會保留。', [{
        label: '清除',
        run: function () {
          if (store.state().currentLayerId !== layerId) {
            showMessage('這份清單目前不能修改，請先按這份清單的「切到這份」再清除。');
            return;
          }

          apply(removeNotesChange(layerId, ids, now()));
        }
      }], undefined, undefined, true);
    }

    function askRemove(layerId) {
      var entry = findEntry(store.state(), layerId);

      if (!entry) {
        return;
      }

      ask('確定移除清單「' + displayNames(store.state())[layerId] + '」（' + entry.file.notes.length + ' 筆）？整份清單會移除，這個瀏覽器不再保留。' + (shell.getFolder() ? '資料夾裡的檔案不會刪除。' : ''), [{
        label: '移除',
        run: function () {
          if (listRows[layerId]) {
            // 自行移除時不提示名稱沒有變更
            listRows[layerId].renaming = false;
          }

          apply(removeLayerChange(layerId));
        }
      }], undefined, undefined, true);
    }

    // 依鍵沿用既有的列，只在順序不同時搬動，保住列內的焦點與文字
    function reconcile(container, rows, items, create, update) {
      var keys = items.map(function (item) {
        return item.key;
      });

      // 先移除多餘的列，其餘的列順序不變時就不必搬動
      Object.keys(rows).forEach(function (key) {
        if (keys.indexOf(key) < 0) {
          container.removeChild(rows[key].node);
          delete rows[key];
        }
      });

      items.forEach(function (item, index) {
        var row = Object.prototype.hasOwnProperty.call(rows, item.key) ? rows[item.key] : (rows[item.key] = create(item));
        update(row, item);

        if (container.children[index] !== row.node) {
          container.insertBefore(row.node, container.children[index] || null);
        }
      });
    }

    function createListRow(item) {
      var layerId = item.key;
      var row = { node: document.createElement('li'), renaming: false, expanded: false };
      row.node.className = 'shell-layer-item';
      var head = addBox(row.node, 'shell-layer-title');
      var label = document.createElement('label');
      label.className = 'shell-layer-check';
      head.appendChild(label);
      row.label = label;
      row.check = document.createElement('input');
      row.check.type = 'checkbox';
      label.appendChild(row.check);
      row.swatch = addText(label, 'span', '', 'shell-layer-swatch');
      row.name = addText(label, 'span', '', 'shell-layer-name');
      row.count = addText(label, 'span', '', 'shell-layer-count');
      row.badge = addText(head, 'span', '編輯中', 'shell-layer-badge');
      row.check.addEventListener('change', function () {
        apply(visibleLayerChange(layerId, row.check.checked));

        // 只有一份清單時勾選後核取方塊收起
        if (row.check.hidden) {
          row.more.focus();
        }
      });

      var actions = addBox(row.node, 'shell-inspect-actions shell-layer-actions');
      row.use = addButton(actions, '切到這份', function () {
        // 各清單標註的操作按鈕隨之出現或收起，版面位移
        collapsedAt = Date.now();
        apply(editLayerChange(layerId));
        // 按鈕隨之收起
        (row.check.hidden ? row.more : row.check).focus();
      });
      row.only = addButton(actions, '只看這份', function () {
        apply(showLayersChange(layerId));
      });
      row.more = addButton(actions, '⋯', function () {
        row.expanded = !row.expanded;

        if (!row.expanded) {
          collapsedAt = Date.now();
        }

        render();
      });

      row.panel = addBox(row.node, 'shell-layer-more');
      row.panel.id = 'shellLayerMore-' + layerId;
      row.more.setAttribute('aria-controls', row.panel.id);
      var panelActions = addBox(row.panel, 'shell-inspect-actions');
      row.rename = addButton(panelActions, '改名', function () {
        // 已在輸入中時不以原名稱蓋掉輸入的文字
        if (row.renaming) {
          row.form.input.focus();
          return;
        }

        row.renaming = true;
        render();
        openNameForm(row.form, row.rawName);
      });
      row.exporter = addButton(panelActions, '匯出', function () {
        exportLayer(layerId);
      });
      row.clear = addButton(panelActions, '清除標註', function () {
        askClear(layerId);
      });
      row.remove = addButton(panelActions, '移除清單', function () {
        askRemove(layerId);
      });
      row.exportHint = addText(row.panel, 'p', '沒有標註，無法匯出。', 'shell-inspect-line shell-inspect-styles');

      // 檢視狀態沒有「改名」按鈕，或選單已收起時，焦點改放到「⋯」
      function refocus() {
        (row.rename.hidden || row.panel.hidden ? row.more : row.rename).focus();
      }

      function close() {
        row.renaming = false;
        render();
        refocus();
      }

      row.form = createNameForm(row.node, '清單名稱', '儲存', function (name) {
        row.renaming = false;
        // 對象固定為按下「改名」的這一份
        folder.touch(layerId);
        apply(renameLayerChange(layerId, name, now()));

        if (findEntry(store.state(), layerId)) {
          refocus();
        } else {
          showMessage('這份清單已不存在，名稱沒有變更。');
        }
      }, close);
      return row;
    }

    function updateListRow(row, item) {
      var entry = item.entry;
      var total = entry.file.notes.length;
      var editable = mode === 'edit';

      row.rawName = entry.file.layer.name;
      row.check.checked = !!entry.visible;
      row.swatch.style.background = item.color;
      row.name.textContent = item.name;
      row.count.textContent = '（' + total + ' 筆）';
      row.badge.hidden = !editable || !item.current;
      row.swatch.textContent = item.code;
      row.swatch.classList.toggle('shell-layer-swatch-code', !!item.code);
      // 唯一一份且已勾選時沒有可切換的內容；停用使點名稱不會取消勾選
      var fixed = item.count === 1 && !!entry.visible;
      row.check.hidden = fixed;
      row.check.disabled = fixed;
      row.label.classList.toggle('shell-layer-check-fixed', fixed);
      row.use.hidden = !editable || item.current;
      row.use.setAttribute('aria-label', '切到這份：' + item.name);
      row.only.hidden = item.count < 2;
      row.only.setAttribute('aria-label', '只看這份：' + item.name);
      row.rename.hidden = !editable;
      row.rename.setAttribute('aria-label', '改名：' + item.name);
      var moreLabel = (editable ? '更多：改名、匯出、移除' : '更多：匯出') + '（' + item.name + '）';
      row.more.setAttribute('aria-label', moreLabel);
      row.more.setAttribute('title', moreLabel);
      row.more.setAttribute('aria-expanded', String(row.expanded));
      row.panel.hidden = !row.expanded;
      row.exporter.disabled = total === 0;
      row.exportHint.textContent = editable && item.current ? '沒有標註，無法匯出或清除。' : '沒有標註，無法匯出。';
      row.exportHint.hidden = total > 0;
      row.clear.hidden = !editable || !item.current;
      row.clear.disabled = total === 0;
      row.remove.hidden = !editable;
      // 改名中切到檢視時保留輸入欄，照常可儲存
      row.form.node.hidden = !row.renaming;
    }

    function createGroupRow() {
      var row = { node: document.createElement('li') };
      row.node.className = 'shell-layer-heading';
      row.swatch = addText(row.node, 'span', '', 'shell-layer-swatch');
      row.name = addText(row.node, 'span', '', 'shell-layer-name');
      return row;
    }

    function updateGroupRow(row, item) {
      row.swatch.style.background = item.color;
      row.name.textContent = item.name;
    }

    function createNoteRow(item) {
      var row = { node: document.createElement('li'), editing: false };
      row.node.className = 'shell-note-item';
      var title = addBox(row.node, 'shell-layer-title');
      row.swatch = addText(title, 'span', '', 'shell-layer-swatch');
      row.title = addText(title, 'span', '', 'shell-inspect-styles shell-note-title');
      row.comment = addText(row.node, 'div', '', 'shell-note-comment');
      row.missing = addText(row.node, 'div', '找不到元素', 'shell-note-missing');
      row.editor = addBox(row.node);
      row.editor.hidden = true;
      row.input = addInput(row.editor, 'textarea', '修改意見', COMMENT_LIMIT);
      row.input.rows = 3;
      var editActions = addBox(row.editor, 'shell-inspect-actions');
      addButton(editActions, '儲存', function () {
        saveNote(row);
      });
      addButton(editActions, '取消', function () {
        row.editing = false;
        render();
      });
      row.actions = addBox(row.node, 'shell-inspect-actions');
      addButton(row.actions, '修改', function () {
        row.editing = true;
        row.input.value = row.item.note.comment || '';
        render();
        row.input.focus();
      });
      addButton(row.actions, '刪除', function () {
        var current = row.item;

        ask('確定刪除第 ' + current.label + ' 筆標註？', [{
          label: '刪除',
          run: function () {
            if (store.state().currentLayerId !== current.layerId) {
              showMessage('這份清單目前不能修改，請先按這份清單的「切到這份」再刪除。');
              return;
            }

            setMessage('');
            apply(removeNotesChange(current.layerId, [current.note.id], now()));
          }
        }], undefined, undefined, true);
      });
      shell.linkMarker(row.node, item.key);
      return row;
    }

    function locationText(note) {
      return note.screenName + (note.viewName ? '／' + note.viewName : '') + (note.dialogName ? '（彈窗：' + note.dialogName + '）' : '');
    }

    function updateNoteRow(row, item) {
      row.item = item;
      row.swatch.style.background = item.color;
      row.title.textContent = '#' + item.label + '　' + locationText(item.note);
      row.comment.textContent = item.note.comment || '（未填修改意見）';
      row.comment.hidden = row.editing;
      row.missing.hidden = !isMissing(item);
      row.editor.hidden = !row.editing;
      row.actions.hidden = !item.current || row.editing || mode !== 'edit';
    }

    // 同一筆標註只保留最後的內容；面板收起時開啟，讓使用者看到詢問
    function queueRestore(kept) {
      restoreQueue = restoreQueue.filter(function (other) {
        return other.layerId !== kept.layerId || other.note.id !== kept.note.id;
      });
      restoreQueue.push(kept);
      revealPanel();
    }

    // 正在修改的標註已不在圖層內時，保留輸入的文字
    function rescueRow(row) {
      var note = JSON.parse(JSON.stringify(row.item.note));

      note.comment = clip(row.input.value.trim(), COMMENT_LIMIT);
      row.editing = false;
      queueRestore({ layerId: row.item.layerId, layerName: row.item.rawLayerName, note: note });
    }

    function restoreNote(kept) {
      kept.note.updatedAt = now();

      if (store.apply(restoreNoteChange(demo, kept.layerId, kept.layerName, kept.note)) === 'limit') {
        store.apply(restoreNoteChange(demo, randomId(), defaultLayerName(store.state()), kept.note));
        setMessage('原本的清單已有 ' + NOTE_LIMIT + ' 筆標註，這筆改放到新的清單。');
      }
    }

    // 其他確認進行中時先等待，結束後的 render 會再呼叫
    function showRestore() {
      if (restoreQueue.length === 0 || !ui.confirm.hidden) {
        return;
      }

      var kept = restoreQueue[0];

      function finish() {
        restoreQueue = restoreQueue.filter(function (other) {
          return other !== kept;
        });
      }

      ask('第 ' + kept.note.no + ' 筆標註已不在清單「' + kept.layerName + '」內。尚未儲存的意見：' + kept.note.comment, [{
        label: '重新加入',
        run: function () {
          finish();
          restoreNote(kept);
        }
      }], '放棄', finish);
      // 誤按 Enter 時保留文字，因此焦點不放在「放棄」
      ui.confirm.querySelector('button').focus();
    }

    function saveNote(row) {
      var item = row.item;

      if (!item.current) {
        showMessage('這份清單目前不能修改，請先' + (mode === 'edit' ? '' : '切到「編輯」，') + '按這份清單的「切到這份」再儲存。');
        return;
      }

      var result = store.apply(editNoteChange(item.layerId, item.note.id, clip(row.input.value.trim(), COMMENT_LIMIT), now()));

      if (result === 'missing') {
        rescueRow(row);
      }

      row.editing = false;
      render();
    }

    function isMissing(item) {
      var note = item.note;

      return !!missing[item.key] || !shell.hasLocation(note.screenId, note.viewId, note.dialogId);
    }

    function noteItems(includeKeys) {
      var state = store.state();
      var names = displayNames(state);
      var codes = layerCodes(state);
      var listed = [];

      state.layers.forEach(function (entry) {
        var layerId = entry.file.layer.id;

        entry.file.notes.forEach(function (note) {
          var key = layerId + '/' + note.id;

          if (entry.visible || (includeKeys && includeKeys[key])) {
            listed.push({
              key: key,
              layerId: layerId,
              layerName: names[layerId],
              rawLayerName: entry.file.layer.name,
              color: layerColor(entry),
              current: layerId === state.currentLayerId,
              label: (codes[layerId] || '') + note.no,
              note: note
            });
          }
        });
      });

      return listed;
    }

    // 標記在檢視與編輯狀態顯示
    function syncMarkers() {
      var markers = [];
      var checked = store.state().layers.filter(function (entry) {
        return entry.visible;
      }).length;

      if (mode !== 'off') {
        markers = noteItems().map(function (item) {
          return {
            key: item.key,
            screenId: item.note.screenId,
            viewId: item.note.viewId,
            dialogId: item.note.dialogId,
            selector: item.note.pick.selector,
            tagName: item.note.pick.tagName,
            label: item.label,
            color: item.color,
            title: '標註 ' + item.label + (checked > 1 ? '　' + item.layerName : ''),
            text: item.note.comment || '（未填修改意見）'
          };
        });
      }

      shell.setMarkers(markers);
    }

    function renderList() {
      var editing = {};

      store.takeLost().forEach(queueRestore);
      Object.keys(noteRows).forEach(function (key) {
        var row = noteRows[key];

        if (!row.editing) {
          return;
        }

        if (findNote(findEntry(store.state(), row.item.layerId), row.item.note.id)) {
          editing[key] = true;
        } else {
          rescueRow(row);
        }
      });

      var items = noteItems(editing);
      var state = store.state();
      var names = displayNames(state);
      var current = findEntry(state, state.currentLayerId);
      var rows = [];
      var total = 0;
      var checked = state.layers.filter(function (entry) {
        return entry.visible;
      }).length;
      // 列出未勾選清單中修改中的標註時，也要標出所屬清單
      var headings = checked > 1 || items.some(function (item) {
        return !findEntry(state, item.layerId).visible;
      });

      state.layers.forEach(function (entry) {
        var layerId = entry.file.layer.id;
        var own = items.filter(function (item) {
          return item.layerId === layerId;
        });

        total += entry.file.notes.length;

        if (headings && own.length > 0) {
          rows.push({ key: 'group:' + layerId, group: true, name: names[layerId], color: layerColor(entry) });
        }

        rows = rows.concat(own);
      });

      renderChooser(state, names, checked);
      reconcile(ui.notes, noteRows, rows, function (item) {
        return item.group ? createGroupRow() : createNoteRow(item);
      }, function (row, item) {
        (item.group ? updateGroupRow : updateNoteRow)(row, item);
      });
      // 修改中的標註在所屬清單取消勾選後仍列出，但不計入筆數與複製範圍
      var shownCount = noteItems().length;
      ui.listHeading.textContent = '標註清單（' + shownCount + ' 筆）';
      notesTab.textContent = '標註（' + shownCount + '）';
      ui.empty.hidden = total > 0;
      ui.empty.textContent = mode === 'edit' ? '尚無標註。點選畫面元素即可新增。' : '尚無標註。切到「編輯」後點選畫面元素即可新增。';
      ui.unchecked.hidden = total === 0 || shownCount > 0;
      ui.unchecked.textContent = checked === 0
        ? '沒有勾選任何清單。勾選清單即可看到標註。'
        : '勾選中的清單沒有標註。勾選其他清單即可看到。';
      ui.copy.disabled = shownCount === 0;
      ui.copyHint.hidden = shownCount > 0;
      // 只有一份且可修改時不需說明去處；唯一一份不能修改時，新標註會另建清單
      ui.target.hidden = state.layers.length === 0 || (state.layers.length === 1 && !!current);
      ui.target.textContent = '加入：' + (current ? names[state.currentLayerId] : '新的清單');
      ui.viewHint.hidden = mode !== 'view';
      // 詢問可能在本次重繪中開啟面板而改變狀態
      renderModeButtons();
      showRestore();
    }

    function renderChooser(state, names, checked) {
      var editable = mode === 'edit';
      var count = state.layers.length;
      var current = findEntry(state, state.currentLayerId);
      var codes = layerCodes(state);

      Object.keys(listRows).forEach(function (key) {
        if (listRows[key].renaming && !findEntry(state, key)) {
          listRows[key].renaming = false;
          showMessage('這份清單已不存在，名稱沒有變更。');
        }
      });
      reconcile(ui.lists, listRows, state.layers.map(function (entry) {
        var layerId = entry.file.layer.id;

        return { key: layerId, entry: entry, name: names[layerId], color: layerColor(entry), code: codes[layerId] || '', current: entry === current, count: count };
      }), createListRow, updateListRow);

      ui.pickHint.hidden = !editable || count === 0 || !!current;
      ui.editHint.hidden = !editable || count < 2;
      ui.filterHint.hidden = count < 2;
      ui.lists.hidden = count === 0;
      ui.addLayer.hidden = !editable;
      ui.showAll.hidden = checked === count;
    }

    // 連接資料夾後的詢問：檔案衝突、尚未載入的標註檔與格式錯誤的檔案。內容沒變時不重建，保住勾選
    function renderFolder() {
      var connected = !!shell.getFolder();
      var conflicts = connected ? folder.conflicts() : [];
      var unloaded = connected ? folder.unloaded() : [];
      var bad = connected ? folder.bad() : [];
      var copies = connected ? folder.copies() : [];
      var names = displayNames(store.state());
      var signature = JSON.stringify([conflicts, unloaded.map(function (item) {
        return item.id;
      }), bad, copies]);

      if (signature === ui.folderSignature) {
        return;
      }

      ui.folderSignature = signature;

      while (ui.folder.firstChild) {
        ui.folder.removeChild(ui.folder.firstChild);
      }

      conflicts.forEach(function (conflict) {
        var box = addBox(ui.folder, 'shell-inspect-confirm');
        addText(box, 'p', '「' + names[conflict.id] + '」在資料夾裡的檔案 ' + conflict.name +
          (conflict.empty ? ' 是空的，可能是上次沒有寫完，或被別人清空。' : ' 已被別人改過，尚未寫入。'), 'shell-inspect-line');
        var actions = addBox(box, 'shell-inspect-actions');
        var adopt = addButton(actions, '採用資料夾的內容', function () {
          var file = folder.adopt(conflict.id);
          file.demoId = demo.idValid ? demo.id : '';
          apply(importLayerChange(file, true));
        });
        adopt.disabled = !conflict.usable;
        addButton(actions, '以目前內容覆寫', function () {
          folder.overwrite(conflict.id);
          render();
        });
      });

      if (unloaded.length > 0) {
        var box = addBox(ui.folder, 'shell-layer-chooser');
        addText(box, 'p', '資料夾裡有尚未載入的標註檔，勾選要載入的清單。', 'shell-inspect-line');
        var choices = unloaded.map(function (item) {
          var label = addText(box, 'label', '', 'shell-layer-check');
          var input = document.createElement('input');
          input.type = 'checkbox';
          label.appendChild(input);
          addText(label, 'span', item.file.layer.name + '（' + item.file.notes.length + ' 筆，' + item.name + '）' +
            (demo.idValid && item.file.demoId && item.file.demoId !== demo.id ? '，來自另一個 Demo「' + item.file.demoTitle + '」' : ''),
            'shell-layer-name');
          return { input: input, item: item };
        });
        addButton(addBox(box, 'shell-inspect-actions shell-layer-footer'), '載入勾選的清單', function () {
          choices.forEach(function (choice) {
            if (!choice.input.checked) {
              return;
            }

            var file = JSON.parse(JSON.stringify(choice.item.file));
            file.demoId = demo.idValid ? demo.id : '';
            folder.loaded(choice.item.id);
            store.apply(importLayerChange(file, false));
          });
          render();
        });
      }

      copies.forEach(function (copy) {
        addText(ui.folder, 'p', '這些檔案是同一份清單：' + copy.names.join('、') + '。目前使用 ' + copy.used +
          '，確認不需要其他檔案後，可自行從資料夾刪除。', 'shell-inspect-message');
      });

      if (bad.length > 0) {
        addText(ui.folder, 'p', '以下檔案格式不正確，沒有載入：' + bad.join('、'), 'shell-inspect-message');
      }
    }

    function renderStatus() {
      var status = store.status();
      var remove = mode === 'edit' ? '再移除不需要的清單。' : '再切到「編輯」移除不需要的清單。';

      ui.status.textContent = status === 'full' ? '瀏覽器空間已滿，這次變更尚未儲存。空間由所有 Demo 共用，請先匯出，' + remove
        : status === 'blocked' ? '這個瀏覽器無法儲存標註，關閉頁面前請先匯出。'
          : shell.getFolder() ? '存在這台電腦的瀏覽器，並寫入 Demo 資料夾的 annotations。'
            : '存在這台電腦的瀏覽器。要給別人看，請匯出標註檔。';
    }

    function render() {
      var notice = store.takeNotice();

      if (notice) {
        setMessage(notice);
        revealPanel();
      }

      renderList();
      renderStatus();
      renderFolder();
      syncMarkers();
      folder.schedule();
    }

    function buildPrompt() {
      var lines = ['請依下列 Demo 標註修改畫面。', 'Demo：' + demo.title];
      var items = noteItems();
      var groups = {};

      items.forEach(function (item, index) {
        groups[item.layerId] = true;
        var note = item.note;
        var pick = note.pick;
        var rect = pick.rect || {};
        var styles = STYLE_KEYS.map(function (key) {
          return key + '=' + (pick.styles && pick.styles[key] !== undefined ? pick.styles[key] : '');
        }).join('; ');

        lines.push('[' + (index + 1) + '] 畫面：' + note.screenId + '（' + note.screenName + '）');
        lines.push('清單：' + item.layerName);
        lines.push('子頁：' + locationText(note));
        lines.push('元素：' + pick.selector);
        lines.push('data-testid：' + (pick.testId || '無'));
        lines.push('位置：x=' + rect.x + ', y=' + rect.y + ', w=' + rect.width + ', h=' + rect.height + '（px，相對畫面可視區；預覽 ' + note.previewText + '）');
        lines.push('樣式：' + styles);
        lines.push('修改意見：' + note.comment);

        if (isMissing(item)) {
          lines.push('狀態：找不到元素');
        }
      });

      return {
        text: lines.join('\n'),
        summary: '已複製 ' + Object.keys(groups).length + ' 份清單共 ' + items.length + ' 筆，請貼到 AI 對話中。'
      };
    }

    function copyText(text, summary) {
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

      function done() {
        ui.manual.hidden = true;
        // 捲到訊息時按鈕會移位，連按的第二下不應按到別的按鈕
        collapsedAt = Date.now();
        showMessage(summary);
      }

      function fallback() {
        if (fallbackCopy()) {
          done();
          return;
        }

        setMessage('');
        ui.manual.hidden = false;
        ui.manualText.value = text;
        ui.manualText.focus();
        ui.manualText.select();
      }

      if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
        navigator.clipboard.writeText(text).then(done, fallback);
        return;
      }

      fallback();
    }

    function renderModeButtons() {
      Object.keys(modeButtons).forEach(function (key) {
        modeButtons[key].classList.toggle('shell-btn-active', key === mode);
        modeButtons[key].setAttribute('aria-pressed', String(key === mode));
      });
      modeButtons.edit.disabled = textEditing || (mode !== 'edit' && !shell.getContext());

      if (textEditing) {
        modeButtons.edit.setAttribute('title', TEXT_EDITING_REASON);
      } else {
        modeButtons.edit.removeAttribute('title');
      }

      ui.viewHint.textContent = textEditing ? TEXT_EDITING_REASON + '。' : VIEW_HINT;
    }

    buildPanel();

    Object.keys(modeButtons).forEach(function (key) {
      modeButtons[key].addEventListener('click', function () {
        setMode(key);
      });
    });

    // 使用者切到「標註」分頁時，關閉狀態改為檢視
    document.addEventListener('demo-shell:notes-tab', function () {
      if (mode === 'off') {
        mode = 'view';
        render();
      }
    });

    document.addEventListener('demo-shell:folder-change', function () {
      folder.connect();
      render();
    });

    document.addEventListener('demo-shell:text-editing', function (event) {
      textEditing = event.detail.editing;

      if (textEditing && mode === 'edit') {
        leaveEdit();
      }

      render();
    });

    // 面板收合後看不到編輯的操作對象，因此編輯狀態改為檢視，其他不變
    document.addEventListener('demo-shell:panel-collapsed', function () {
      if (mode === 'edit') {
        leaveEdit();
        render();
      }
    });

    document.addEventListener('demo-shell:pick', function (event) {
      if (mode === 'edit') {
        pending = event.detail;
        // 加入清單前可能換頁或改變預覽大小，記下點選當時的值
        pending.preview = shell.getPreview();
        setMessage('');
        showPending();
        openPanel();
        ui.comment.focus();
      }
    });

    // 焦點在外框時由此處理 Esc，在畫面內時由畫面端回報。輸入法選字中的 Esc 只取消選字
    document.addEventListener('keydown', function (event) {
      if (event.key === 'Escape' && mode === 'edit' && !event.isComposing) {
        event.preventDefault();
        setMode('view');
      }
    });

    document.addEventListener('demo-shell:inspect-cancel', function () {
      if (mode === 'edit') {
        setMode('view');
      }
    });

    // 換頁時捨棄沒有輸入文字的點選
    document.addEventListener('demo-shell:context-change', function () {
      discardEmptyPending();

      renderModeButtons();
    });

    document.addEventListener('demo-shell:marker-status', function (event) {
      var detail = event.detail;

      if (!!missing[detail.key] === detail.missing) {
        return;
      }

      if (detail.missing) {
        missing[detail.key] = true;
      } else {
        delete missing[detail.key];
      }

      renderList();
    });

    document.addEventListener('demo-shell:mark-pointed', function (event) {
      Object.keys(noteRows).forEach(function (key) {
        noteRows[key].node.classList.toggle('shell-linked', key === event.detail.key);
      });
    });

    window.addEventListener('storage', function (event) {
      if (event.key === store.key || event.key === null) {
        store.reload();
        render();
      }
    });

    window.addEventListener('beforeunload', function (event) {
      if (store.hasUnsaved() || restoreQueue.length > 0) {
        event.preventDefault();
        event.returnValue = '';
      }
    });

    if (!demo.idValid) {
      var nav = document.querySelector('.shell-nav');

      if (nav) {
        addText(nav, 'p', 'Demo 識別碼未設定，移動資料夾後會看不到原本的標註。', 'shell-empty');
      }
    }

    render();
  }

  var edition = document.body ? document.body.getAttribute('data-edition') : null;

  if (edition === 'client' || edition === 'dev') {
    window.DemoLayerFile = { parse: parseLayerFile };

    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', createShell);
    } else {
      createShell();
    }
  } else if (document.body && document.body.hasAttribute('data-screen-id') && window.parent !== window) {
    createAgent();
  }
})();
