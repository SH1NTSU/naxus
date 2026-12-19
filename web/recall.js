/* Recall: search across everything you watched or read with Naxus (top of the Notes tab).
   Swift does the searching (Recall.swift); this file is the field, the results and the cited answer. */
(()=>{ 'use strict';
const slot=NX.slot('notes');if(!slot)return;
const el=(tag,cls,text)=>{const e=document.createElement(tag);if(cls)e.className=cls;if(text!=null)e.textContent=text;return e};

const root=el('div');root.id='rc';
root.innerHTML='<div class="rc-field"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5"/></svg>'
  +'<input id="rc-in" type="text" placeholder="Search everything you watched or read" aria-label="Search everything you watched or read" autocomplete="off" spellcheck="false">'
  +'<button id="rc-x" class="rc-x" title="Clear  esc" aria-label="Clear search"><kbd>esc</kbd></button></div>'
  +'<div id="rc-meta" class="rc-meta"></div><div id="rc-out"></div>';
slot.append(root);
const input=root.querySelector('#rc-in'),meta=root.querySelector('#rc-meta'),out=root.querySelector('#rc-out');

/* state */
let stats=null;        // {pages, words, bytes} from Swift, null until it answers
let seq=0;             // id of the newest search; replies with another id are stale
let res=null;          // the reply being shown
let slow=false;        // the first reply is taking a while: show a skeleton
let items=[],sel=0;    // what the arrow keys move through, and where they are
let ans=null;          // {q, state:'load'|'stream'|'done'|'err', text, sources, err, empty}
let timer=0,slowTimer=0,raf=0,shown=false;
const query=()=>input.value.trim();

/* ---------- opening things ---------- */
/* The page at the moment of a hit: t= for YouTube, a text fragment (scrolls to the words) for articles. */
function link(url,t,video,words){
  if(typeof url!=='string'||!/^https:\/\//i.test(url))return null;
  let u;try{u=new URL(url)}catch(e){return null}
  if(video&&t!=null&&(/(^|\.)youtube\.com$/.test(u.hostname)||u.hostname==='youtu.be')){u.searchParams.set('t',Math.max(0,Math.floor(t))+'s');return u.href}
  if(!video&&words&&!u.hash)return u.href+'#:~:text='+encodeURIComponent(words).replace(/-/g,'%2D');
  return u.href}
function open(url,t,video,words){const l=link(url,t,video,words);if(l)NX.post({type:'openurl',url:l});else NX.toast('This page has no link Naxus can open')}
function openNote(name){NX.post({type:'opennotefile',name});NX.toast('Opening note')}
/* A few words starting at the first match, for the text fragment. */
function fragment(hit){const r=(hit.ranges||[])[0];if(!r)return '';
  return String(hit.snippet).slice(r[0]).replace(/…$/,'').split(/\s+/).slice(0,4).join(' ').replace(/[.,;:!?"”’)\]]+$/,'')}
function ago(t){if(!t)return '';const s=Date.now()/1000-t;return s<90?'just now':s<5400?Math.round(s/60)+' min ago':s<86400?Math.round(s/3600)+' h ago':Math.round(s/86400)+' d ago'}

/* ---------- rendering ---------- */
/* Text with the matched words marked. Ranges are [start, length] in UTF-16 units, as JS strings count. */
function marked(node,text,ranges){text=String(text??'');let at=0;
  for(const r of (Array.isArray(ranges)?ranges:[]).filter(r=>Array.isArray(r)).sort((a,b)=>a[0]-b[0])){
    const a=r[0]|0,b=a+(r[1]|0);if(a<at||b<=a||b>text.length)continue;
    if(a>at)node.append(text.slice(at,a));
    node.append(el('mark','rc-m',text.slice(a,b)));at=b}
  if(at<text.length)node.append(text.slice(at));return node}

function metaText(){const on=NX.prefs.library!==false;
  if(query()&&res){const p=res.total|0,n=(res.notes||[]).length;
    return p||n?[p?p+(p===1?' page':' pages'):'',n?n+(n===1?' note':' notes'):''].filter(Boolean).join(' · '):''}
  if(!stats)return '';
  const count=stats.pages.toLocaleString()+(stats.pages===1?' page':' pages')+' searchable';
  if(!on)return stats.pages?count+' · not saving new ones':'The library is off, so nothing is kept to search. Turn it on in Settings, under Learning.';
  return stats.pages?count:'Pages and videos you open with Naxus become searchable here.'}

function pageRow(r){const row=el('div','rc-pg'),head=el('div','rc-head'),sub=el('small','rc-sub');
  head.append(marked(el('b','rc-t'),r.title||'Untitled',r.titleRanges));
  sub.append(el('span','rc-where',[r.host,r.video?'video':'page',ago(r.saved)].filter(Boolean).join(' · ')));
  const fg=el('button','rc-fg','forget');fg.title='Remove this page from search';
  fg.onclick=e=>{e.stopPropagation();
    if(!fg.classList.contains('rc-arm')){fg.classList.add('rc-arm');fg.textContent='forget this page?';return}
    NX.send('recall.forget',{key:r.key});row.remove();NX.toast('Removed from search')};
  fg.onblur=()=>{fg.classList.remove('rc-arm');fg.textContent='forget'};
  sub.append(fg);head.append(sub);row.append(head);
  const whole=()=>open(r.url,null,r.video,'');head.onclick=whole;
  const hits=Array.isArray(r.hits)?r.hits:[];
  if(!hits.length){items.push({el:head,run:whole});if(r.summary)row.append(el('div','rc-sum',r.summary))}
  for(const h of hits){const d=el('div','rc-hit'),t=typeof h.t==='number'?h.t:null;
    if(t!=null)d.append(el('span','tsp',NX.fmt(t)));
    d.append(marked(el('span','rc-sn'),h.snippet,h.ranges));
    const run=()=>open(r.url,t,r.video,fragment(h));d.onclick=run;row.append(d);items.push({el:d,run})}
  return row}

function noteRow(n){const d=el('div','rc-hit rc-note'),run=()=>openNote(n.note);
  d.append(marked(el('b','rc-nn'),n.note,n.titleRanges));
  if(n.snippet)d.append(marked(el('span','rc-sn'),n.snippet,n.ranges));
  d.onclick=run;items.push({el:d,run});return d}

function skeleton(){const d=el('div','rc-pg');d.innerHTML='<span class="shim" style="width:55%"></span><span class="shim"></span><span class="shim" style="width:80%"></span>';return d}

function render(){const q=query(),active=!!q;
  root.classList.toggle('rc-on',active);root.classList.toggle('rc-has',!!input.value);
  meta.textContent=metaText();items=[];
  const frag=document.createDocumentFragment();
  if(active&&!res){if(slow)frag.append(skeleton())}
  else if(active){const pages=res.results||[],notes=res.notes||[];
    for(const r of pages)frag.append(pageRow(r));
    if(res.total>pages.length)frag.append(el('div','rc-more',(res.total-pages.length)+' more '+(res.total-pages.length===1?'page matches':'pages match')+'. Add a word to narrow it down.'));
    if(notes.length){frag.append(el('div','lbl rc-lbl','In your notes'));for(const n of notes)frag.append(noteRow(n))}
    if(!pages.length&&!notes.length)frag.append(el('div','rc-none',stats&&!stats.pages?'Nothing to search yet. Pages and videos you open with Naxus are kept from now on.':'Nothing you watched or read matches that.'));
    else frag.append(askBlock(q))}
  out.classList.toggle('rc-new',active&&!shown);shown=active&&!!res;
  out.replaceChildren(frag);
  sel=Math.max(0,Math.min(sel,items.length-1));paint()}

function paint(){items.forEach((it,i)=>it.el.classList.toggle('rc-sel',i===sel))}
function move(d){if(!items.length)return;sel=Math.max(0,Math.min(items.length-1,sel+d));paint();items[sel].el.scrollIntoView({block:'nearest'})}

/* ---------- ask across everything ---------- */
function askBlock(q){
  if(!ans||ans.q!==q){const b=el('button','rc-ask');b.append(el('span','','Ask Naxus across everything'),el('kbd','','⌘⏎'));
    b.onclick=ask;items.push({el:b,run:ask});return b}
  const box=el('div','rc-ans'),lbl=el('div','lbl','Across everything'),body=el('div','rc-body');body.id='rc-body';
  if(ans.state==='load'||ans.state==='stream'){const s=el('button','tsp','stop');s.onclick=stop;lbl.append(s)}
  else if(!ans.empty){const a=el('button','tsp',ans.state==='err'?'retry':'ask again');a.onclick=ask;lbl.append(a)}
  box.append(lbl,body);paintAnswer(body);
  if(ans.sources.length&&ans.state!=='err'){const list=el('div','rc-srcs');
    for(const s of ans.sources){const row=el('div','rc-src');row.append(el('span','rc-n',String(s.n)),el('span','rc-st',s.title||'Untitled'));
      if(s.note)row.append(el('span','rc-sk','note'));else if(typeof s.t==='number')row.append(el('span','tsp',NX.fmt(s.t)));else if(s.host)row.append(el('span','rc-sk',s.host));
      row.onclick=()=>openSource(s.n);list.append(row)}
    box.append(list)}
  return box}

function openSource(n){const s=ans&&ans.sources.find(x=>x.n===n);if(!s)return;
  if(s.note)openNote(s.title);else open(s.url,typeof s.t==='number'?s.t:null,s.video,'')}

/* The answer as reading text. [n] becomes a chip that opens source n; times are left as plain text
   because a seek chip would move the video in front of you, not the one being cited. */
function paintAnswer(body){body=body||root.querySelector('#rc-body');if(!body||!ans)return;
  if(ans.state==='err'){body.className='rc-body rc-err';body.textContent=ans.err;return}
  if(!ans.text){body.className='rc-body';body.innerHTML='<div class="think"><i></i></div>';
    body.firstChild.append(ans.sources.length?'Reading '+ans.sources.length+(ans.sources.length===1?' excerpt…':' excerpts…'):'Finding the right excerpts…');return}
  body.className='rc-body'+(ans.state==='stream'?' rc-live':'');
  const known=new Set(ans.sources.map(s=>s.n));
  body.innerHTML=NX.md(ans.text).replace(/\[(\d{1,2}(?:\s*,\s*\d{1,2})*)\]/g,(m,list)=>{const ns=list.split(',').map(x=>+x.trim());
    return ns.every(n=>known.has(n))?ns.map(n=>'<span class="tsp rc-c" data-n="'+n+'">'+n+'</span>').join(''):m});
  body.querySelectorAll('.tsp:not(.rc-c)').forEach(x=>x.replaceWith(x.textContent));
  body.querySelectorAll('.rc-c').forEach(x=>x.onclick=()=>openSource(+x.dataset.n))}

function ask(){const q=query();if(!q)return;
  ans={q,state:'load',text:'',sources:[],err:'',empty:false};NX.send('recall.ask',{q});render();
  const b=root.querySelector('.rc-ans');if(b)b.scrollIntoView({block:'nearest'})}
function stop(){if(!ans)return;NX.send('recall.cancel');
  if(ans.text){ans.state='done';render()}else{ans=null;render()}}
function dropAnswer(){if(!ans)return;if(ans.state==='load'||ans.state==='stream')NX.send('recall.cancel');ans=null}

NX.on('msg:recall.answer.start',d=>{if(!ans||!d||ans.q!==d.q)return;
  ans.sources=(Array.isArray(d.sources)?d.sources:[]).filter(s=>s&&typeof s.n==='number');ans.state='stream';render()});
NX.on('msg:recall.answer.delta',d=>{if(!ans||ans.state!=='stream'||!d)return;ans.text+=String(d.d??'');
  if(!raf)raf=requestAnimationFrame(()=>{raf=0;paintAnswer()})});
NX.on('msg:recall.answer.done',d=>{if(!ans||ans.state!=='stream')return;ans.text=String(d&&d.text||ans.text);ans.state='done';render()});
NX.on('msg:recall.answer.error',d=>{if(!ans||ans.state==='done')return;if(d&&d.q&&d.q!==ans.q)return;
  ans.state='err';ans.err=String(d&&d.error||'No answer. Try again.');ans.empty=!!(d&&d.empty);render()});

/* ---------- searching ---------- */
function search(){const q=query();if(!q)return;NX.send('recall.search',{q:input.value,id:++seq})}
function changed(){clearTimeout(timer);clearTimeout(slowTimer);slow=false;
  if(ans&&ans.q!==query())dropAnswer();
  if(!query()){seq++;res=null;sel=0;render();return}
  timer=setTimeout(search,120);
  if(!res)slowTimer=setTimeout(()=>{if(!res&&query()){slow=true;render()}},350);
  render()}
input.oninput=changed;
function clear(){input.value='';changed()}
root.querySelector('#rc-x').onclick=()=>{clear();input.focus()};

NX.on('msg:recall.results',d=>{if(!d||d.id!==seq||!query())return;clearTimeout(slowTimer);slow=false;
  const fresh=!res||res.q!==d.q;res=d;if(fresh)sel=0;render()});
NX.on('msg:recall.stats',d=>{if(!d)return;stats={pages:d.pages|0,words:d.words|0,bytes:d.bytes|0};meta.textContent=metaText()});
NX.on('msg:recall.forgot',()=>{if(query())search()});
NX.on('prefs',()=>{meta.textContent=metaText()});

input.onkeydown=e=>{
  if(e.key==='ArrowDown'){e.preventDefault();move(1)}
  else if(e.key==='ArrowUp'){e.preventDefault();move(-1)}
  else if(e.key==='Enter'){e.preventDefault();if(e.metaKey){if(res&&((res.results||[]).length||(res.notes||[]).length))ask()}else if(items[sel])items[sel].run()}
  else if(e.key==='Escape'&&input.value){e.preventDefault();e.stopPropagation();clear()}};  /* Esc on an empty field closes the panel as usual */

const refresh=()=>NX.send('recall.stats');
input.onfocus=refresh;
NX.on('tab',id=>{if(id==='hist')refresh()});
NX.on('open',o=>{const h=NX.$('#hist');if(o&&h&&h.classList.contains('on'))refresh()});
NX.cmd('Search everything',()=>{NX.tab('hist');setTimeout(()=>{input.focus();input.select()},30)});
render();
})();
