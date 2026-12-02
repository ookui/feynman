'use strict';
let editor, session, lastBody;
const host=document.querySelector('#editor');
function send(note) { webkit.messageHandlers.reader.postMessage({...note,file:session.file,id:session.editID}); }
function assetURL(path) {
  const base=session.file.split('/').slice(0,-1), parts=path.split('/');
  while(base.length && parts.length && base[0]===parts[0]) { base.shift(); parts.shift(); }
  return 'feynman-image://local/?file='+encodeURIComponent(session.file)+'&src='+encodeURIComponent('../'.repeat(base.length)+parts.map(encodeURIComponent).join('/'));
}
function replaceSelectedImage(fileName, body, start, raw, value) {
  if (session.file !== fileName || editor.getText() !== body || body.slice(start, start + raw.length) !== raw) return;
  editor.locate(start, raw.length);
  editor.action('insertText', value);
}
let imageAlignmentActions = [];
function render(data) {
  if(editor && data.editID===session.editID && data.file===session.file) return;
  ManualHighlight.useColor(data.highlightColor);
  editor?.destroy(); session=data;lastBody=data.body;
  editor=SimaEditor.create(host,{text:data.body,path:data.file,
    writeTableClipboard:(text,whole)=>webkit.messageHandlers.tableCopy.postMessage({id:data.editID,text,whole}),
    onPasteImages:()=>webkit.messageHandlers.notePaste.postMessage({id:data.editID, imageOriginals:true}),
    onAsset:async file=>(await importImage(file,data.file)).path,
    onError:message=>send({action:'error',message}),
    onLink:href=>send({action:'link',href}),
    onImageMenu(point, image, items, native, range) {
      imageAlignmentActions = items.map(item => item[1]);
      send({action:'imageMenu', src:image.src, title:image.alt, raw:range.raw, start:range.start,
            body:editor.getText(), x:point.x, y:point.y});
    },
    onChange(){
      const next=editor.getText();
      let start=0,oldEnd=lastBody.length,end=next.length;
      while(start<oldEnd && start<end && lastBody[start]===next[start])start++;
      while(oldEnd>start && end>start && lastBody[oldEnd-1]===next[end-1]){oldEnd--;end--;}
      send({action:'change',start,length:oldEnd-start,value:next.slice(start,end),caret:end,composing:host.querySelector('.sima-composing')!=null});
      lastBody=next;
    }
  });
  if (data.initialCommand === 'image.source') {
    editor.selectImageAt(data.editOffset || 0, data.viewportY);
  } else {
    editor.locate(data.editOffset || 0, data.selectionLength || 0, data.viewportY);
    if (data.initialInsertion) editor.action('insertText', data.initialInsertion);
    else if (data.initialCommand) performEditorCommand(data.initialCommand);
  }
  if (data.initialInsertion || data.initialCommand) send({action:"didStartRich"});
}
// The system pasteboard carries HTML tables, rich links and native screenshots.
async function pasteNote(event) {
  if (!event.isTrusted || event.defaultPrevented || event.target.closest('dialog,.sima-table-block,.sima-image-caption,.sima-composing')) return;
  event.preventDefault();
  const active = editor, original = active.getText(), id = session.editID;
  const {anchor, head} = active.getState().selection;
  const start = Math.min(anchor, head), end = Math.max(anchor, head);
  const plain = event.clipboardData?.getData('text/plain') || '';
  const html = event.clipboardData?.getData('text/html') || '';
  try {
    const value = await webkit.messageHandlers.notePaste.postMessage({id, selection:original.slice(start,end), html, plain});
    if (active !== editor || active.getText() !== original || session.editID !== id) return;
    const current = active.getState().selection;
    if (current.anchor !== anchor || current.head !== head) return;
    let text = value ?? plain;
    if (!text) return;
    if (SimaRender.parse(text).some(block => block.type === 'table')) {
      if (start && !original.slice(0,start).endsWith('\n\n')) text = '\n\n' + text;
      if (end < original.length && !original.slice(end).startsWith('\n\n')) text += '\n\n';
    }
    active.action('insertText', text);
  } catch (err) { if (active === editor) send({action:'error', message:err.message}); }
}
host.addEventListener('paste', pasteNote);
// A file-only pasteboard may not produce a WebKit paste event in a textarea.
host.addEventListener('keydown', event => {
  if (event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey && !event.isComposing &&
      event.key.toLowerCase() === 'v' && event.target.matches('textarea')) pasteNote(event);
});
function performEditorCommand(id) {
  if(id==='open')return;
  if(id==='edit.find'){
    let term='',index=-1,hits=[];
    showDocumentFind((q,dir)=>{
      if(term!==q||!dir){term=q;hits=[];index=-1;const rx=new RegExp(q.replace(/[.*+?^${}()|[\]\\]/g,'\\$&'),'giu');for(const m of editor.getText().matchAll(rx))hits.push({start:m.index,length:m[0].length});}
      if(!hits.length){editor.setHighlights([]);return;}
      index=(index+(dir||1)+hits.length)%hits.length;editor.showSearchResult(hits,hits[index]);
    },()=>editor.setHighlights([]));return;
  }
  if(id==='edit.link') return choosePageLink(editor, session.editID);
  return editor.action(id);
}

// The rich editor may transfer a dragged selection into a textarea on mouseup.
const highlightTools=document.createElement('div');
highlightTools.className='highlight-tools';
highlightTools.hidden=true;
document.body.append(highlightTools);
ManualHighlight.addButtons(highlightTools,command=>{
  highlightTools.hidden=true;
  performEditorCommand(command);
});
document.addEventListener('mouseup',event=>{
  if (!host.contains(event.target) || !session?.editable || event.button!==0) return;
  const {clientX,clientY}=event;
  queueMicrotask(()=>{
    const selection=editor.getState().selection;
    if (selection.anchor===selection.head || document.querySelector('dialog[open]')) return;
    highlightTools.hidden=false;
    const box=highlightTools.getBoundingClientRect();
    highlightTools.style.left=Math.max(4,Math.min(clientX,innerWidth-box.width-5))+'px';
    highlightTools.style.top=Math.max(4,Math.min(clientY+8,innerHeight-box.height-5))+'px';
  });
});
for (const type of ['mousedown','keydown','input','scroll']) document.addEventListener(type,event=>{
  if (!highlightTools.contains(event.target)) highlightTools.hidden=true;
},true);

function dropPageLink(file, link, x, y) {
  if (session?.file !== file || !session.editable || document.querySelector('dialog[open]')) return false;
  const at = editor.dropOffset(x,y);
  editor.locate(at,0,y);
  editor.action('insertText', markdownPageLink(link));
  return true;
}
