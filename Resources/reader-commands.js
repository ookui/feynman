function sourcePoint(node, offset, strict=false) {
  const parent=node.nodeType===Node.TEXT_NODE ? node.parentElement : node;
  let owner=parent;
  while(owner && owner!==article && !editableSpan(owner))owner=owner.parentElement;
  const span=owner && editableSpan(owner);
  if(!span)return strict ? null : 0;
  return pointInSpan(owner,span,node,offset) ?? (strict ? null : span.start);
}
function pointInSpan(owner,span,node,offset) {
  const raw=span.quote?.text ?? state.body.slice(span.start,span.end);
  const projection=owner.matches('pre') ? {text:raw,offset:n=>n} : ManualHighlight.textProjection(raw);
  const source=projection.text;
  const walker=document.createTreeWalker(owner,NodeFilter.SHOW_TEXT);
  let at=0;
  while(walker.nextNode()){
    const n=walker.currentNode,found=source.indexOf(n.data,at);
    if(found<0||found+n.length>source.length)continue;
    if(n===node) {
      const pos=projection.offset(found+offset);
      return span.start+(span.quote ? span.quote.offset(pos) : pos);
    }
    at=found+n.length;
    if (n.parentElement.closest('a') && source.startsWith('](',at)) {
      const end=source.indexOf(')',at+2);
      if (end>=0) at=end+1;
    }
  }
  return null;
}
function performEditorCommand(command) {
  if(command==='edit.find') return showReaderFind();
  if(!state?.editable)return;
  if(activeBlock?.grid && command.startsWith('table.') && command!=='table.insert'){
    activeBlock.grid.action(command.slice(6));return;
  }
  const highlighting=command.startsWith('format.highlight');
  let start=state.sourceOffset||0, length=0;
  const selection=getSelection();
  if(activeBlock?.field && !activeBlock.grid){
    const field=activeBlock.field;start=fieldStart(activeBlock)+field.selectionStart;length=field.selectionEnd-field.selectionStart;
  }else if(activeBlock) {
    start=blockCaret(activeBlock);
    if (highlighting && activeBlock.grid && activeBlock.range) {
      start=activeBlock.start+activeBlock.range[0];
      length=activeBlock.range[1]-activeBlock.range[0];
    }
  }
  else if(selection.rangeCount && article.contains(selection.anchorNode)){
    const range=selection.getRangeAt(0);
    if (range.collapsed) start=sourcePoint(range.startContainer,range.startOffset);
    else {
      const walker=document.createTreeWalker(article,NodeFilter.SHOW_TEXT);
      let first,last;
      while(walker.nextNode()) {
        const n=walker.currentNode;
        if(!n.length || !range.intersectsNode(n) || n.parentElement?.closest('button,details')) continue;
        if(n===range.startContainer && range.startOffset===n.length || n===range.endContainer && range.endOffset===0) continue;
        if(!n.data.trim() && n.parentElement===article) continue;
        first ??= n;
        last=n;
      }
      if(first && last) {
        const a=sourcePoint(first,first===range.startContainer ? range.startOffset : 0,highlighting);
        const b=sourcePoint(last,last===range.endContainer ? range.endOffset : last.length,highlighting);
        if (a!==null && b!==null) { start=a; length=Math.max(0,b-a); }
      }
    }
  }
  if (highlighting && length) {
    const body=activeBlock ? paragraphBody(activeBlock) : state.body, path=file, sessionID=state.editID;
    const apply=color=>{
      if (path!==file || !state.editable || sessionID!==state.editID ||
          body!==(activeBlock ? paragraphBody(activeBlock) : state.body)) return;
      const change=ManualHighlight.edit(body,start,start+length,color);
      if (!change) return;
      const step={manualHighlight:true,start:change.start,removed:body.slice(change.start,change.end),
        value:change.value,caret:change.start+change.value.length,restoreCaret:start};
      if (state.editID) {
        getSelection().removeAllRanges();
        recordBlockSplice(step);
      } else commitRange(step);
    };
    if (command==='format.highlight.choose') ManualHighlight.choose(apply);
    else apply(command==='format.highlight.clear' ? 'clear' : 'toggle');
    return;
  }
  if (command==='format.highlight.choose') { ManualHighlight.choose(()=>{}); return; }
  if (highlighting && !length) { tell('请先选中要高亮的文字。'); return; }
  send({action:'rich',command,start,length});
}
async function dropPageLink(path, link, x, y) {
  if (file !== path || !state?.editable) return false;
  const edit = activeBlock, body = edit ? paragraphBody(edit) : state.body;
  const field = edit?.field;
  let at;
  if (field && document.elementFromPoint(x,y) === field && !edit.grid) {
    at = fieldStart(edit) + caretLayout.measure(field, measure => {
      const row = Math.min(field.value.length, caretLayout.lowerBound(field.value.length, n => measure(n).bottom > y));
      return caretLayout.nearest(field, measure, measure(row).top, x);
    });
  } else {
    const point = document.caretRangeFromPoint(x,y);
    at = point && article.contains(point.startContainer) && point.startContainer !== article
      ? sourcePoint(point.startContainer,point.startOffset) : y < article.getBoundingClientRect().top ? 0 : state.body.length;
    if (edit && at >= edit.end) at += blockValue(edit).length - (edit.end - edit.start);
  }
  const markdown=await insertionForPageLink(path,link);
  if (file!==path || edit!==activeBlock || body!==(edit ? paragraphBody(edit) : state.body)) return false;
  if (edit) flushField(edit);
  send({action:'rich', start:Math.min(body.length, at), body, insertion:markdown, command:markdown.startsWith('<video ') ? 'insertMedia' : undefined, viewportY:y});
  return true;
}
document.addEventListener('dragover',e=>{if(state?.editable && e.dataTransfer.types.includes('Files'))e.preventDefault();});
document.addEventListener('drop',async e=>{
  if(!state?.editable)return;
  const files=Array.from(e.dataTransfer.files);
  if(!files.length)return;
  e.preventDefault();
  const path=file, body=activeBlock ? paragraphBody(activeBlock) : state.body;
  const point=document.caretRangeFromPoint(e.clientX,e.clientY);
  const at=activeBlock?.field===e.target ? blockCaret(activeBlock) : point && article.contains(point.startContainer) ? sourcePoint(point.startContainer,point.startOffset) : body.length;
  try{
    const links=[];for(const item of files)links.push((await importMedia(item,path)).markdown);
    if(file===path)send({action:'rich',body,start:at,command:'insertMedia',insertion:links.join('\n\n')});
  }catch(err){tell(err.message);}
});

// A Finder file paste on a reading page has no native textarea to receive it.
async function pasteAtReadingPosition(event) {
  if (!event.isTrusted || event.defaultPrevented || !state?.editable || activeBlock || !getSelection().isCollapsed ||
      event.target.closest('input,textarea,button,video,dialog,select')) return;
  const path = file, body = state.body, selection = getSelection();
  const at = selection.anchorNode && article.contains(selection.anchorNode) && selection.anchorNode !== article
    ? sourcePoint(selection.anchorNode, selection.anchorOffset) : body.length;
  event.preventDefault();
  try {
    const value = await webkit.messageHandlers.selectionClipboard.postMessage({file:path, body, action:'pasteMedia'});
    if (file === path && state.body === body && !activeBlock && value) {
      send({action:'rich', body, start:at, insertion:value, command:'insertMedia'});
    }
  } catch (error) { tell(error.message); }
}
document.addEventListener('paste', pasteAtReadingPosition);
document.addEventListener('keydown', event => {
  if (event.metaKey && !event.shiftKey && !event.altKey && !event.isComposing && event.key.toLowerCase() === 'v') pasteAtReadingPosition(event);
});

function showReaderFind() {
  let lastIndex, term='', matches=[], current=-1;
  showDocumentFind((query,dir)=>{
    CSS.highlights?.delete('document-find-active');
    if (activeBlock) { window.find(query,false,dir<0,true,false,false,false); return; }
    if (!dir || lastIndex!==index || query!==term) {
      const literal=new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g,'\\$&'),'giu');
      matches=Array.from(index.text.matchAll(literal),m=>({start:m.index,end:m.index+m[0].length}));
      lastIndex=index; term=query; current=-1;
    }
    if (!matches.length) return;
    current=current<0 ? (dir<0 ? matches.length-1 : 0) : (current+dir+matches.length)%matches.length;
    const {start,end}=matches[current];
    const first=index.spans.find(s=>s.start<=start && start<s.end);
    const last=index.spans.find(s=>s.start<end && end<=s.end);
    if (first?.element.nodeType===Node.TEXT_NODE && last?.element.nodeType===Node.TEXT_NODE) {
      const range=document.createRange();
      range.setStart(first.element,start-first.start);
      range.setEnd(last.element,end-last.start);
      first.element.parentElement.scrollIntoView({block:'center',inline:'nearest'});
      CSS.highlights.set('document-find-active',new Highlight(range));
    }
  },()=>CSS.highlights?.delete('document-find-active'));
}

function blockSearchRange(target, span, hit) {
  const walker=document.createTreeWalker(target,NodeFilter.SHOW_TEXT);
  const raw=state.body.slice(span.start,span.end);
  let cursor=0, first,last;
  while(walker.nextNode()){
    const node=walker.currentNode, local=raw.indexOf(node.data,cursor);
    if(local<0)continue;
    cursor=local+node.length;
    const start=span.start+local;
    if(!first && start+node.length>hit.start && start<hit.start+hit.length)first=[node,Math.max(0,hit.start-start)];
    if(first && start<hit.start+hit.length)last=[node,Math.min(node.length,hit.start+hit.length-start)];
  }
  if(first && last){
    const range=document.createRange();range.setStart(...first);range.setEnd(...last);
    return range;
  }
}

function revealSearchHit(hit) {
  CSS.highlights?.delete('search-active');
  if (!hit) { window.scrollTo(0, 0); return; }
  const block=mappedBlocks(true).filter(el=>{
    const span=editableSpan(el);
    return span && span.start<=hit.start && span.end>=hit.start;
  }).at(-1);
  if (!block) return;
  const cell=tableSources.has(block) && tableSearchResult(block,hit);
  const target=cell?.target || block;
  const range=cell ? cell.range : blockSearchRange(block,editableSpan(block),hit);
  target.scrollIntoView({block:'center',inline:'nearest'});
  if (range) {
    if(window.Highlight)CSS.highlights.set('search-active',new Highlight(range));
    const rect=range.getBoundingClientRect();
    if(rect.height)scrollBy(0,rect.top-innerHeight*.35);
  }
}
