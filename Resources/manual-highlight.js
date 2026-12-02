// Tana Light tag fills, sampled in the original theme's Display P3 colour space.
const ManualHighlight = (() => {
  const palette = {
    person: ['浅黄绿',237,240,215], mom: ['杏橙',252,236,211],
    investlog: ['薄荷绿',221,243,236], org: ['浅蓝',229,238,254],
    books: ['灰蓝',232,238,246], event: ['淡紫',239,235,247],
    insight: ['丁香紫',243,236,245], project: ['浅粉',248,234,242]
  };
  let preferred='person';
  function useColor(key) { preferred=valid(key) ? key : 'person'; }
  const close = '</mark>';
  const open = color => '<mark data-hl="' + color + '">';
  const wrap = (text,color) => color && text ? open(color) + text + close : text;
  const valid = color => Object.hasOwn(palette,color);
  const openColor = tag => {
    const key = /^<mark data-hl="([a-z]+)">$/.exec(tag)?.[1];
    return valid(key) ? key : null;
  };
  function installStyles() {
    const style = document.createElement('style');
    style.textContent = Object.entries(palette).map(([key,[,r,g,b]]) =>
      '[data-hl="' + key + '"]{background-color:color(display-p3 ' + [r,g,b].map(n=>n/255).join(' ') + ')}'
    ).join('\n');
    document.head.append(style);
  }
  // Ignore invisible mark attributes when mapping a rendered selection back to Markdown.
  function visibleSource(raw) {
    return raw.includes('<mark') ? raw.replace(/<mark data-hl="[a-z]+">|<\/mark>/g, tag=>'\0'.repeat(tag.length)) : raw;
  }
  // WebKit reports UTF-16 offsets in rendered text. Decode entities once and
  // keep their original boundaries (e.g. one displayed & occupies five source characters in &amp;).
  function textProjection(raw) {
    const text=visibleSource(raw);
    if (!text.includes('&')) return {text,offset:n=>n};
    const decoder=document.createElement('textarea'), positions=[0];
    let value='',cursor=0;
    for (const match of text.matchAll(/&(?:#\d+|#x[\da-f]+|[a-z][a-z\d]*);/gi)) {
      while (cursor<match.index) { value+=text[cursor++]; positions.push(cursor); }
      decoder.innerHTML=match[0];
      const decoded=decoder.value;
      value+=decoded;
      for (let i=1;i<=decoded.length;i++) positions.push(i===decoded.length ? cursor+match[0].length : cursor);
      cursor+=match[0].length;
    }
    while (cursor<text.length) { value+=text[cursor++]; positions.push(cursor); }
    return {text:value,offset:n=>positions[n]};
  }
  function addButtons(toolbar,run) {
    for (const [label,command] of [['高亮','format.highlight'],['颜色…','format.highlight.choose']]) {
      const button = document.createElement('button');
      button.textContent = label;
      button.title = label==='高亮' ? '高亮所选文字' : '选择或清除高亮颜色';
      button.onmousedown = e => e.preventDefault();
      button.onclick = () => run(command);
      toolbar.append(button);
    }
  }
  function choose(apply) {
    if (document.querySelector('dialog[open]')) return;
    const dialog = document.createElement('dialog');
    dialog.className = 'highlight-picker';
    dialog.setAttribute('aria-label','选择高亮颜色');
    const colors = document.createElement('div');
    for (const [key,[label]] of Object.entries(palette)) {
      const button = document.createElement('button');
      button.dataset.hl = key;
      button.textContent = label;
      button.setAttribute('aria-pressed',String(key===preferred));
      button.onclick = () => {
        preferred=key;
        send({action:'highlightColor',color:key});
        dialog.close(); apply(key);
      };
      colors.append(button);
    }
    const clear = document.createElement('button'), cancel = document.createElement('button');
    clear.textContent = '清除高亮';
    clear.onclick = () => { dialog.close(); apply('clear'); };
    cancel.textContent = '取消';
    cancel.onclick = () => dialog.close();
    dialog.append(colors,clear,cancel);
    dialog.addEventListener('close',()=>dialog.remove(),{once:true});
    document.body.append(dialog);
    dialog.showModal();
  }

  // Work on inline text leaves, so headings, list markers, table separators and
  // link destinations never acquire a mark. Each original source splice is undoable together.
  function edit(body, from, to, color) {
    if (color==='toggle') return edit(body,from,to,preferred) ?? edit(body,from,to,'clear');
    if (from >= to || (!valid(color) && color !== 'clear')) return null;
    const next = color === 'clear' ? null : color, edits = [];
    let local,spans;
    function change(raw, at, old, prefix='', suffix='') {
      if (next===old || !raw) return;
      for (const span of spans) {
        const first=Math.max(at,span.pos), last=Math.min(at+raw.length,span.pos+span.length);
        if (last<=first) continue;
        const start=span.start+first-span.pos, part=raw.slice(first-at,last-at);
        const a=Math.max(0,from-start), z=Math.min(part.length,to-start);
        if (a>=z || !part.slice(a,z).trim()) continue;
        const value=wrap(part.slice(0,a),old)+wrap(part.slice(a,z),next)+wrap(part.slice(z),old);
        local.push({start:start-prefix.length,end:start+part.length+suffix.length,
          pos:first-prefix.length,until:last+suffix.length,value});
      }
    }
    function wholeToken(raw,at,visible) {
      // An implicit reference or bare URL derives its target from its label.
      // Mark the complete token when its visible text is selected.
      const span=spans.find(s=>s.pos<=at && at+raw.length<=s.pos+s.length);
      const offset=raw.indexOf(visible);
      if (!span || offset<0 || !next) return;
      const start=span.start+at-span.pos, label=start+offset;
      if (from<=label && to>=label+visible.length) local.push({start,end:start+raw.length,
        pos:at,until:at+raw.length,value:wrap(raw,next)});
    }
    function visit(tokens, at) {
      for (let i=0;i<tokens.length;i++) {
        const token = tokens[i], raw = token.raw;
        const old = token.type === 'html' && openColor(raw);
        if (old) {
          // Marks created here enclose one inline run. Include the tags when
          // splitting or clearing it so partial recolours never leave nested marks.
          let end=i+1;
          while (end<tokens.length && !(tokens[end].type==='html' && tokens[end].raw===close)) end++;
          if (end<tokens.length && !tokens.slice(i+1,end).some(t=>/[\r\n]/.test(t.raw))) {
            const inside = tokens.slice(i+1,end).map(t=>t.raw).join('');
            change(inside,at+raw.length,old,raw,close);
            at+=raw.length+inside.length+close.length; i=end; continue;
          }
        }
        if (token.type === 'text' && !token.tokens) {
          let offset=0;
          for (const match of raw.matchAll(/==([^=\s](?:[^=\r\n]*?[^=\s])?)==/g)) {
            change(raw.slice(offset,match.index),at+offset,null);
            change(match[1],at+match.index+2,'person','==','==');
            offset=match.index+match[0].length;
          }
          change(raw.slice(offset),at+offset,null);
        } else if (token.type==='codespan' || token.type==='link' && !/^\[.*\](?:\(|\[[^\]]+\])/.test(raw)) {
          wholeToken(raw,at,token.text);
        } else if (token.tokens && ['link','em','strong','del','text'].includes(token.type)) {
          const inside = token.tokens.map(t=>t.raw).join('');
          const start = raw.indexOf(inside,token.type === 'link' && raw.startsWith('[') ? 1 : 0);
          if (start>=0) visit(token.tokens,at+start);
        } else if (token.type==='escape') {
          change(raw,at,null);
        }
        at += raw.length;
      }
    }
    SimaRender.eachInlineSource(body,from,to,(raw,rows,env) => {
      local=[]; spans=rows.filter(row=>row.start<to && row.start+row.length>from);
      const lexer=new marked.Lexer();
      for (const [key,reference] of Object.entries(env.references ?? {})) lexer.tokens.links[key.toLowerCase()]=reference;
      const task=/^\[[ xX]\][ \t]+/.exec(raw);
      const prefix=task?.[0].length ?? 0;
      visit(lexer.inlineTokens(raw.slice(prefix)),prefix);
      if (!local.length) return;
      // Reparse the complete inline block, including multiline emphasis and
      // reference definitions. Only the annotation may change its rendering.
      let after=raw;
      for (let i=local.length-1;i>=0;i--) {
        const e=local[i];
        after=after.slice(0,e.pos)+e.value+after.slice(e.until);
      }
      const unmarked = text => SimaRender.inline(text,env).replace(/<mark(?: data-hl="[a-z]+")?>|<\/mark>/g,'');
      if (unmarked(raw)===unmarked(after)) edits.push(...local);
    });
    if (!edits.length) return null;
    const start=edits[0].start,end=edits.at(-1).end;
    let value='',cursor=start;
    for (const e of edits) { value+=body.slice(cursor,e.start)+e.value; cursor=e.end; }
    return {start,end,value};
  }
  if (typeof document!=='undefined') installStyles();
  return {useColor,valid,openColor,visibleSource,textProjection,addButtons,choose,edit};
})();
