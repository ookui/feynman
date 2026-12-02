const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const resources = path.join(__dirname,'../Resources');
const context = vm.createContext({
  markdownit: require(path.join(resources,'SimaQ/editor/vendor/markdown-it.min.js')),
  marked: require(path.join(resources,'marked.umd.js'))
});
for (const file of ['manual-highlight.js','SimaQ/editor/render.js','SimaQ/tables.js']) {
  vm.runInContext(fs.readFileSync(path.join(resources,file),'utf8'),context);
}
const highlight = vm.runInContext('ManualHighlight',context);
const mark = (text,color) => '<mark data-hl="' + color + '">' + text + '</mark>';
function apply(text,from,to,color) {
  const step = highlight.edit(text,from,to,color);
  return step ? text.slice(0,step.start)+step.value+text.slice(step.end) : text;
}

const original = '成本与利润。';
for (const color of ['person','mom','investlog','org','books','event','insight','project']) {
  const saved = apply(original,3,5,color);
  assert.equal(saved,'成本与'+mark('利润',color)+'。');
  assert.equal(context.SimaRender.render(saved).trim(),'<p>'+saved+'</p>');
  const at = saved.indexOf('利润');
  const partial = apply(saved,at,at+1,'clear');
  assert.equal(partial,'成本与利'+mark('润',color)+'。');
  assert.equal(apply(saved,0,saved.length,'clear'),original);
}
const old = '以前的 ==高亮==。';
assert.equal(apply(old,old.indexOf('高亮'),old.indexOf('高亮')+2,'org'),'以前的 '+mark('高亮','org')+'。');
const structural = [
  '# 研究', '', '- [x] **成本**与[利润](feynman:profit)', '  - 下一级', '',
  '> 跨行 **加粗', '> 仍然加粗**。', '', '| 名称 | 数量 |','| :--- | ---: |','| 公司 | 3 |',
  '', '```js','const x = "重点";','```', '', '[报告][r]','', '[r]: https://example.com/report'
].join('\r\n');
const saved = apply(structural,0,structural.length,'project');
for (const expected of ['# '+mark('研究','project'),'- [x] **'+mark('成本','project')+'**',
  '['+mark('利润','project')+'](feynman:profit)','  - '+mark('下一级','project'),
  '**'+mark('加粗','project')+'\r\n> '+mark('仍然加粗','project')+'**',
  '| '+mark('公司','project')+' | '+mark('3','project')+' |',
  '[r]: https://example.com/report','const x = "重点";']) assert.ok(saved.includes(expected),expected);
assert.equal(apply(saved,0,saved.length,'clear'),structural);
const emphasis = '前 '+mark('12345','org')+' 后';
assert.equal(apply(emphasis,emphasis.indexOf('23'),emphasis.indexOf('23')+2,'event'),
  '前 '+mark('1','org')+mark('23','event')+mark('45','org')+' 后');
highlight.useColor('books');
assert.equal(apply(original,0,2,'toggle'),mark('成本','books')+'与利润。');
assert.equal(apply(mark(original,'books'),0,100,'toggle'),original);
assert.equal(apply(original,0,0,'org'),original);
assert.equal(apply(original,0,4,'invalid'),original);
assert.ok(!context.SimaRender.inline('<mark data-hl="org" onclick="bad()">x</mark>').startsWith('<mark'));
console.log('通过八色渲染、局部换色与清除、旧标记、跨段与多行格式、列表、表格、链接、代码保护及颜色偏好');
