/*
 * Demo 外框行為。
 * 僅使用原生 DOM API，不引入任何框架、CDN 資源、fetch 或 XHR。
 * 資料來源為 demo-data.js 掛載的 window.DemoData，確保 file:// 協定下可直接雙擊開啟。
 */
(function () {
  'use strict';

  var data = window.DemoData || { title: 'UI Demo', screens: [] };

  var currentScreenIndex = 0;
  var annotationOn = false;
  var frameWidth = null;

  // 外框版本由入口檔 body 的 data-edition 決定：client 為客戶版，dev 為開發版。
  // 缺少或未知值時以客戶版渲染，並於畫面清單下方提示。
  var editionAttr = document.body.getAttribute('data-edition');
  var editionKnown = editionAttr === 'client' || editionAttr === 'dev';
  var edition = editionKnown ? editionAttr : 'client';

  var el = {
    title: document.getElementById('shellTitle'),
    screenList: document.getElementById('screenList'),
    frame: document.getElementById('screenFrame'),
    frameWrap: document.getElementById('frameWrap'),
    overlay: document.getElementById('annotationOverlay'),
    summary: document.getElementById('screenSummary'),
    layerRows: document.getElementById('layerRows'),
    businessList: document.getElementById('businessList'),
    designPendingRows: document.getElementById('designPendingRows'),
    substituteRows: document.getElementById('substituteRows'),
    patternRows: document.getElementById('patternRows'),
    techCheckList: document.getElementById('techCheckList'),
    viewportGroup: document.getElementById('viewportGroup'),
    annotationSection: document.getElementById('annotationSection'),
    annotationList: document.getElementById('annotationList'),
    annotationToggle: document.getElementById('annotationToggle'),
    panel: document.getElementById('infoPanel'),
    panelToggle: document.getElementById('panelToggle'),
    resetDemo: document.getElementById('resetDemo')
  };

  function currentScreen() {
    var screen = data.screens[currentScreenIndex];
    return isSelectableScreen(screen) ? screen : null;
  }

  function hasText(value) {
    return typeof value === 'string' && value.trim().length > 0;
  }

  function isSelectableScreen(screen) {
    return !!screen && typeof screen === 'object' && hasText(screen.name) && hasText(screen.file);
  }

  function screenLabel(screen, index) {
    var label = '第 ' + (index + 1) + ' 筆畫面';

    if (screen && hasText(screen.name)) {
      return label + '「' + screen.name + '」';
    }

    if (screen && screen.id !== undefined && screen.id !== null && String(screen.id).length > 0) {
      return label + '（ID：' + String(screen.id) + '）';
    }

    return label;
  }

  function missingScreenFields(screen) {
    var missing = [];

    if (!screen || !hasText(screen.name)) {
      missing.push('名稱（screen.name）');
    }

    if (!screen || !hasText(screen.file)) {
      missing.push('檔案（screen.file）');
    }

    return missing;
  }

  function clear(node) {
    while (node.firstChild) {
      node.removeChild(node.firstChild);
    }
  }

  // 1. 畫面清單：點擊切換 iframe 的 src 並更新說明面板
  function buildScreenList() {
    clear(el.screenList);

    for (var index = 0; index < data.screens.length; index++) {
      var screen = data.screens[index];
      var item = document.createElement('li');
      item.className = 'shell-nav-item';

      if (!isSelectableScreen(screen)) {
        item.classList.add('shell-nav-item-invalid');
        item.textContent = screenLabel(screen, index) + '：資料缺漏：' + missingScreenFields(screen).join('、') + '。';
        el.screenList.appendChild(item);
        continue;
      }

      var button = document.createElement('button');
      button.type = 'button';
      button.className = 'shell-nav-button';
      button.textContent = screen.name;
      (function (screenIndex) {
        button.addEventListener('click', function () {
          selectScreen(screenIndex);
        });
      }(index));
      item.appendChild(button);
      el.screenList.appendChild(item);
    }
  }

  function markActiveNavItem() {
    var items = el.screenList.children;

    for (var i = 0; i < items.length; i++) {
      var button = items[i].querySelector('button');

      if (!button) {
        items[i].classList.remove('shell-nav-item-active');
        continue;
      }

      if (i === currentScreenIndex) {
        items[i].classList.add('shell-nav-item-active');
        button.setAttribute('aria-current', 'page');
      } else {
        items[i].classList.remove('shell-nav-item-active');
        button.removeAttribute('aria-current');
      }
    }
  }

  function selectScreen(index) {
    if (!isSelectableScreen(data.screens[index])) {
      return;
    }

    currentScreenIndex = index;

    var screen = currentScreen();

    if (!screen) {
      return;
    }

    annotationOn = false;
    applyAnnotationInteractionState();
    el.resetDemo.disabled = false;
    el.frame.setAttribute('src', screen.file);
    notifyScreenChange();
    markActiveNavItem();
    renderPanel(screen);
  }

  // 畫面切換或重設後通知外框的其他功能（例如開發版的標註模式），不帶 iframe 內容。
  function notifyScreenChange() {
    document.dispatchEvent(new CustomEvent('demo-shell:screen-change', { detail: { index: currentScreenIndex } }));
  }

  function toArray(value) {
    return Array.isArray(value) ? value : [];
  }

  // 表格資料為空時輸出一列單一儲存格，colSpan 等於欄數
  function renderTable(tbody, items, columnCount, emptyText, toCells) {
    if (!tbody) {
      return;
    }

    clear(tbody);

    if (items.length === 0) {
      var emptyRow = document.createElement('tr');
      var emptyCell = document.createElement('td');
      emptyCell.colSpan = columnCount;
      emptyCell.textContent = emptyText;
      emptyRow.appendChild(emptyCell);
      tbody.appendChild(emptyRow);
      return;
    }

    items.forEach(function (item) {
      var row = document.createElement('tr');
      var source = item && typeof item === 'object' ? item : {};

      toCells(source).forEach(function (value) {
        var cell = document.createElement('td');
        cell.textContent = value || '';
        row.appendChild(cell);
      });

      tbody.appendChild(row);
    });
  }

  // 清單資料為空時輸出一個 li，文字為「無」；項目不是字串時輸出格式提示，不顯示物件內容
  function renderList(list, items) {
    if (!list) {
      return;
    }

    clear(list);

    if (items.length === 0) {
      var empty = document.createElement('li');
      empty.textContent = '無';
      list.appendChild(empty);
      return;
    }

    items.forEach(function (text) {
      var item = document.createElement('li');
      item.textContent = typeof text === 'string' ? text : '（此項資料格式不正確，應為一句文字）';
      list.appendChild(item);
    });
  }

  // 依據文字：每筆「依據：<doc>，<location>：「<excerpt>」」，接「性質：<nature>」，
  // nature 為「推論」時接「（推論來源：<inferredFrom>）」。bases 不是非空陣列時回傳「未附依據」。
  function formatBasis(item) {
    var source = item && typeof item === 'object' ? item : {};
    var bases = Array.isArray(source.bases) ? source.bases : [];

    if (bases.length === 0) {
      return '未附依據';
    }

    var lines = bases.map(function (basis) {
      var entry = basis && typeof basis === 'object' ? basis : {};

      if (!entry.location && !entry.excerpt) {
        return '依據：' + (entry.doc || '');
      }

      return '依據：' + (entry.doc || '') + '，' + (entry.location || '') + '：「' + (entry.excerpt || '') + '」';
    });
    var nature = '性質：' + (source.nature || '');

    if (source.nature === '推論') {
      nature += '（推論來源：' + (source.inferredFrom || '') + '）';
    }

    lines.push(nature);

    return lines.join('\n');
  }

  function appendBasisLine(parent, text) {
    var line = document.createElement('div');
    line.className = 'shell-basis';
    line.textContent = text;
    parent.appendChild(line);
  }

  // 字串項目照舊顯示為一句文字；物件項目顯示問題文字、提問原因與依據；其餘輸出格式提示，不顯示內容
  function renderBusinessQuestions(screen) {
    var list = el.businessList;
    var items = toArray(screen.businessQuestions);

    if (!list) {
      return;
    }

    clear(list);

    if (items.length === 0) {
      var empty = document.createElement('li');
      empty.textContent = '無';
      list.appendChild(empty);
      return;
    }

    items.forEach(function (question) {
      var item = document.createElement('li');

      if (typeof question === 'string') {
        item.textContent = question;
      } else if (question && typeof question === 'object') {
        var text = document.createElement('div');
        text.textContent = typeof question.text === 'string' ? question.text : '（此項資料格式不正確，應為一句文字）';
        item.appendChild(text);

        var why = question.why && typeof question.why === 'object' ? question.why : null;
        appendBasisLine(item, why ? '提問原因：' + (why.kind || '') + '。' + (why.detail || '') : '提問原因：未附');
        appendBasisLine(item, formatBasis(question));
      } else {
        item.textContent = '（此項資料格式不正確，應為一句文字）';
      }

      list.appendChild(item);
    });
  }

  function renderLayers(screen) {
    var layers = toArray(screen.layers);

    renderTable(el.layerRows, layers, 4, '無', function (layer) {
      return [layer.block, layer.level, layer.reason, formatBasis(layer)];
    });

    if (el.layerRows && layers.length > 0) {
      Array.prototype.forEach.call(el.layerRows.rows, function (row) {
        if (row.cells.length >= 4) {
          row.cells[3].className = 'shell-basis';
        }
      });
    }
  }

  function renderDesignPending(screen) {
    renderTable(el.designPendingRows, toArray(screen.designPending), 2, '無', function (item) {
      var candidates = toArray(item.candidates);

      return [item.text, candidates.length === 0 ? '無候選值' : candidates.join('、')];
    });
  }

  function renderSubstitutes(screen) {
    renderTable(el.substituteRows, toArray(screen.substitutes), 3, '無替身', function (substitute) {
      return [substitute.component, substitute.differences, substitute.contractSource];
    });
  }

  function renderPatternSources(screen) {
    var interaction = screen.interaction || {};

    renderTable(el.patternRows, toArray(interaction.patternSources), 2, '無', function (pattern) {
      return [pattern.operation, pattern.source];
    });
  }

  function renderTechChecks(screen) {
    renderList(el.techCheckList, toArray(screen.techChecks));
  }

  // 兩版皆顯示畫面用途與待確認業務問題；其餘區塊只在開發版渲染
  function renderPanel(screen) {
    if (el.summary) {
      el.summary.textContent = screen.summary || '';
    }

    renderBusinessQuestions(screen);

    if (edition !== 'dev') {
      return;
    }

    renderLayers(screen);
    renderDesignPending(screen);
    renderTechChecks(screen);
    renderSubstitutes(screen);
    renderPatternSources(screen);
  }

  // 2. 註解模式：關閉時直接移除疊層 DOM 節點，不使用隱藏樣式
  function renderAnnotations() {
    clear(el.overlay);
    clear(el.annotationList);

    var screen = currentScreen();

    if (!screen || !annotationOn) {
      return;
    }

    (screen.annotations || []).forEach(function (note) {
      var bubble = document.createElement('div');
      bubble.className = 'shell-bubble';
      bubble.style.left = note.x + '%';
      bubble.style.top = note.y + '%';
      bubble.textContent = String(note.no);
      bubble.title = note.text || '';
      el.overlay.appendChild(bubble);

      var line = document.createElement('li');
      line.value = note.no;

      var lineText = document.createElement('div');
      lineText.textContent = note.text || '';
      line.appendChild(lineText);

      // 註解陳述由文件推得的業務規則時附依據；沒有 bases 欄位的註解不顯示依據行
      if (Array.isArray(note.bases) && note.bases.length > 0) {
        appendBasisLine(line, formatBasis(note));
      }

      el.annotationList.appendChild(line);
    });
  }

  function applyAnnotationInteractionState() {
    el.frame.style.pointerEvents = annotationOn ? 'none' : '';
    if (annotationOn) {
      el.frame.setAttribute('tabindex', '-1');
    } else {
      el.frame.removeAttribute('tabindex');
    }
    el.annotationToggle.textContent = '註解模式：' + (annotationOn ? '開' : '關');
    el.annotationToggle.setAttribute('aria-pressed', String(annotationOn));
    renderAnnotations();
    document.dispatchEvent(new CustomEvent('demo-shell:annotation-change', { detail: { on: annotationOn } }));
  }

  function toggleAnnotation() {
    annotationOn = !annotationOn;
    applyAnnotationInteractionState();
  }

  function resetCurrentScreen() {
    annotationOn = false;
    applyAnnotationInteractionState();
    var screen = currentScreen();
    el.resetDemo.disabled = !screen;
    if (!screen) {
      return;
    }
    el.frame.setAttribute('src', screen.file);
    notifyScreenChange();
  }

  // 3. viewport 切換：改變 iframe 容器寬度
  function applyFrameWidth(width) {
    frameWidth = width;
    el.frameWrap.style.width = width + 'px';
  }

  function addNavMessage(text) {
    var message = document.createElement('p');
    message.className = 'shell-empty';
    message.textContent = text;
    el.screenList.parentNode.appendChild(message);
  }

  function isValidDevice(device) {
    return !!device && typeof device === 'object' && hasText(device.label) &&
      typeof device.width === 'number' && isFinite(device.width) &&
      Math.floor(device.width) === device.width && device.width > 0;
  }

  function removeViewportGroup() {
    if (el.viewportGroup && el.viewportGroup.parentNode) {
      el.viewportGroup.parentNode.removeChild(el.viewportGroup);
    }

    el.viewportGroup = null;
  }

  // 寬度按鈕由 demo-data.js 的 devices 決定：2 項以上建立按鈕，1 項只套用寬度，0 項不設固定寬度
  function buildViewportButtons() {
    var valid = [];
    var invalidNumbers = [];

    toArray(data.devices).forEach(function (device, index) {
      if (isValidDevice(device)) {
        valid.push(device);
      } else {
        invalidNumbers.push(index + 1);
      }
    });

    var group = el.viewportGroup;

    if (valid.length >= 2 && group) {
      clear(group);

      valid.forEach(function (device, index) {
        var button = document.createElement('button');
        button.type = 'button';
        button.className = 'shell-btn';
        button.setAttribute('data-width', String(device.width));
        button.textContent = device.label + ' ' + device.width;

        if (index === 0) {
          button.classList.add('shell-btn-active');
        }

        button.addEventListener('click', function () {
          Array.prototype.forEach.call(group.children, function (other) {
            other.classList.remove('shell-btn-active');
          });
          button.classList.add('shell-btn-active');
          applyFrameWidth(device.width);
        });

        group.appendChild(button);
      });

      applyFrameWidth(valid[0].width);
    } else if (valid.length >= 1) {
      removeViewportGroup();
      applyFrameWidth(valid[0].width);
    } else {
      removeViewportGroup();
      frameWidth = null;
      el.frameWrap.style.width = '';
      addNavMessage('尚未於 demo-data.js 登記支援裝置。');
    }

    if (invalidNumbers.length > 0) {
      addNavMessage('支援裝置資料不完整，已略過第 ' + invalidNumbers.join('、') + ' 筆。');
    }
  }

  // 4. 說明面板收合：收合後畫面容器佔滿可用寬度
  function togglePanel() {
    var collapsed = el.panel.classList.toggle('shell-panel-collapsed');
    el.panelToggle.textContent = collapsed ? '展開說明' : '收合說明';
  }

  function init() {
    el.title.textContent = data.title || 'UI Demo';

    buildScreenList();

    if (!editionKnown) {
      addNavMessage('外框版本未設定，只顯示客戶版內容。');
    }

    buildViewportButtons();

    el.annotationToggle.addEventListener('click', toggleAnnotation);
    el.panelToggle.addEventListener('click', togglePanel);
    el.resetDemo.addEventListener('click', resetCurrentScreen);
    el.resetDemo.disabled = !currentScreen();
    applyAnnotationInteractionState();

    var initialScreenIndex = -1;
    for (var i = 0; i < data.screens.length; i++) {
      if (isSelectableScreen(data.screens[i])) {
        initialScreenIndex = i;
        break;
      }
    }

    if (initialScreenIndex >= 0) {
      selectScreen(initialScreenIndex);
    } else if (data.screens.length === 0) {
      var empty = document.createElement('p');
      empty.className = 'shell-empty';
      empty.textContent = '尚未於 demo-data.js 登記任何畫面。';
      el.screenList.appendChild(empty);
    }
  }

  // 提供外框以外的檔案（開發版的 annotate.js）操作外框，不暴露內部狀態。
  window.DemoShell = {
    setAnnotation: function (on) {
      annotationOn = !!on;
      applyAnnotationInteractionState();
    },
    getCurrentScreen: function () {
      var screen = currentScreen();

      return screen ? { id: screen.id, name: screen.name, file: screen.file } : null;
    },
    getFrame: function () {
      return el.frame;
    }
  };

  document.addEventListener('DOMContentLoaded', init);
})();
