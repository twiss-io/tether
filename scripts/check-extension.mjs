// Test link classification without a running browser, a native host or a network.
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
import assert from 'node:assert/strict';
const source=readFileSync(new URL('../chrome-extension/background.js',import.meta.url),'utf8');
const describe=source.slice(source.indexOf('function describe('),source.indexOf('function clickThing('));
const element={isConnected:true,closest:()=>null,getAttribute:()=>null,hasAttribute:()=>false,matches:()=>false};
const context={URL,document:{baseURI:'https://example.com/'},__tether:{
  things:new Map([[1,element]]),name:()=> 'Read',mark:()=> 'stable',field:()=>false,role:()=> 'link'
}};
const classify=runInNewContext(describe+';describe',context);
for(const [href,expected] of [[undefined,''],['/page',''],['https://example.com',''],['http://example.com',''],
  ['tel:123','tel:'],['mailto:test@example.com','mailto:'],['blob:example','blob:'],['custom:example','custom:'],['https://[','invalid']]){
  element.href=href;
  assert.equal(classify(1).scheme,expected);
}
element.href=undefined;
element.closest=s=>s.startsWith('a[')?{getAttribute:()=> 'custom:example'}:null;
assert.equal(classify(1).scheme,'custom:');
console.log('Extension link policy checks passed.');
