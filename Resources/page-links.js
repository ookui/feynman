'use strict';

function markdownPageLink(link, selectedText = '') {
  const title = (selectedText || link.title || link.href).replace(/[\\[\]]/g, '\\$&');
  // Angle-delimited Markdown destinations also accept unmatched parentheses in URLs.
  const href = link.href.replace(/[\s<>\\]/gu, c => encodeURIComponent(c));
  return '[' + title + '](<' + href + '>)';
}

async function insertionForPageLink(file, link, selectedText = '') {
  if (/^(?:project|library|lakehouse):/i.test(link.href) && !link.href.includes('#')) {
    const markdown = await webkit.messageHandlers.attachmentLink.postMessage({file, href:link.href, label:selectedText});
    if (markdown) return markdown;
  }
  return markdownPageLink(link,selectedText);
}

function typedLink(value) {
  const text = value.trim();
  if (/^(https?:\/\/|www\.)/i.test(text)) {
    try {
      const url = new URL(/^www\./i.test(text) ? 'https://' + text : text);
      if (url.hostname) return {title: text, href: url.href, detail: '网页链接'};
    } catch {}
  }
  if (/^(#\S|\.{0,2}\/|(?:project|library|lakehouse|feynman):)/i.test(text))
    return {title: text, href: text, detail: '链接地址'};
  return null;
}

function choosePageLink(active, id) {
  const dialog = document.querySelector('#page-link-picker');
  if (dialog.open) return;
  const input = dialog.querySelector('input'), list = dialog.querySelector('[role=listbox]');
  const status = dialog.querySelector('[role=status]'), insert = dialog.querySelector('[type=submit]');
  const original = active.getText(), {anchor, head} = active.getState().selection;
  const start = Math.min(anchor, head), length = Math.abs(head - anchor);
  const selectedText = original.slice(start, start + length);
  const catalog = new Map();
  let choices = [], index = 0, pending = 2, failed = false;
  const current = () => dialog.open && editor === active && session.editID === id;
  const controller = new AbortController(), events = {signal: controller.signal};
  function select(i) {
    index = i;
    for (const [j, row] of [...list.children].entries()) row.setAttribute('aria-selected', j === index);
    if (list.children[i]) {
      input.setAttribute('aria-activedescendant', list.children[i].id);
      list.children[i].scrollIntoView({block: 'nearest'});
    } else input.removeAttribute('aria-activedescendant');
    insert.disabled = !choices[i];
  }
  function refresh(keepSelection = false) {
    const previous = keepSelection && choices[index]?.href;
    const query = input.value.trim().normalize('NFKC').toLowerCase(), words = query.split(/\s+/);
    const address = typedLink(input.value);
    const matches = [];
    for (const link of catalog.values()) {
      const title = link.title.normalize('NFKC').toLowerCase();
      const full = title + ' ' + link.detail.normalize('NFKC').toLowerCase();
      if (words.every(word => full.includes(word)))
        matches.push({link, rank: title === query ? 0 : title.startsWith(query) ? 1 : title.includes(query) ? 2 : 3});
    }
    matches.sort((a,b) => a.rank - b.rank);
    choices = matches.slice(0,60).map(item => item.link);
    if (address) choices.unshift(address);
    else if (query && (/[/\\]/.test(query) || /\.[a-z0-9]{1,10}(?:[#?].*)?$/i.test(query))) {
      // Keep the original manual entry for relative Markdown destinations.
      const relative = input.value.trim();
      choices.push({title:relative, href:relative, detail:'使用相对路径'});
    }
    list.replaceChildren();
    for (const [i, link] of choices.entries()) {
      const row = document.createElement('div');
      row.id = 'page-link-option-' + i;
      row.setAttribute('role', 'option');
      const title = document.createElement('strong'), detail = document.createElement('small');
      title.textContent = link.title; detail.textContent = link.detail;
      row.append(title, detail);
      row.onmousedown = e => e.preventDefault();
      row.onclick = () => { select(i); submit(); };
      list.append(row);
    }
    status.textContent = pending ? '正在读取页面和文件…' : failed ? '部分链接未能载入' :
      !choices.length ? '没有匹配的页面或文件' : matches.length > 60 ? '显示前 60 项，可继续输入缩小范围' : '';
    select(Math.max(0, choices.findIndex(item => item.href === previous)));
  }
  async function submit() {
    const link = choices[index];
    if (!current() || !link) return;
    if (insert.disabled) return;
    insert.disabled = true;
    let markdown;
    try { markdown = await insertionForPageLink(session.file,link,selectedText); }
    catch (error) { if (current()) { status.textContent=error.message; insert.disabled=false; } return; }
    if (!current()) return;
    dialog.close();
    if (active.getText() !== original) { send({action:'error', message:'正文已更新，请重新选择插入位置。'}); return; }
    active.locate(start, length);
    active.action(markdown.startsWith('<video ') ? 'insertMedia' : 'insertText', markdown);
  }
  dialog.querySelector('form').onsubmit = e => { e.preventDefault(); submit(); };
  dialog.querySelector('[type=button]').onclick = () => dialog.close();
  input.addEventListener('input', () => refresh(), events);
  input.addEventListener('keydown', e => {
    if (e.isComposing || e.keyCode === 229) return;
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      if (choices.length) select((index + (e.key === 'ArrowDown' ? 1 : -1) + choices.length) % choices.length);
    }
  }, events);
  dialog.addEventListener('close', () => {
    controller.abort();
    list.replaceChildren();
    dialog.querySelector('form').onsubmit = null;
    dialog.querySelector('[type=button]').onclick = null;
  }, {once: true});
  input.value = '';
  dialog.showModal();
  input.focus();
  refresh();
  for (const scope of ['pages', 'files']) {
    webkit.messageHandlers.linkCatalog.postMessage({id, scope}).then(rows => {
      if (!current() || controller.signal.aborted) return;
      for (const row of rows) if (scope === 'pages' || !catalog.has(row.href)) catalog.set(row.href, row);
    }).catch(() => { failed = true; }).finally(() => {
      pending--;
      if (current() && !controller.signal.aborted) refresh(true);
    });
  }
}
