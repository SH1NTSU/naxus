/* Language mode: on a foreign-language video the Now tab follows the current caption line like a margin
   note. A line can be explained (translation, words, grammar, pronunciation), single words can be tapped,
   and saved words go to the vocabulary list (lang.* messages, LanguageFeature in Language.swift). */
(()=>{ 'use strict';
const {fmt}=NX;
const slot=NX.slot('now');
if(!slot)return;

/* ---------- state ---------- */
let on=false,lang='',langName='';
let lines=[];                 // [{t, text}] for the current page
let known=new Set();          // lower-cased saved words (surface and dictionary forms) in this language
let count=0;                  // saved words in this language
let live=0,shown=-1;          // line at the playhead, line on display
let pinned=false,hover=false; // pinned: the user chose this line (click, explain, word); hover: pointer rests on the block
let exOpen=false;             // explanation of the shown line is unfolded
const EX=new Map();           // page key|t → {st:'load'|'ok'|'err', data, err}
const WD=new Map();           // page key|t|word → {st, entry, err}
let pop=null;                 // {w, t, el} word popover
let vocOpen=false,vocItems=null;
let exTimer=0,wdTimer=0;
let root=null;
const E={};                   // elements of the block

const h=(tag,cls,text)=>{const e=document.createElement(tag);if(cls)e.className=cls;if(text!=null)e.textContent=text;return e};
const pkey=()=>NX.page?NX.page.key:'';
const exKey=t=>pkey()+'|'+t;
const wdKey=(t,w)=>pkey()+'|'+t+'|'+w.toLowerCase();
const clean=s=>String(s??'').replace(/\s+/g,' ').trim();

/* ---------- words ---------- */
let seg=null,segLang=null;
/* Splits a caption line into [{s, word}] pieces. Intl.Segmenter knows where words end in Chinese, Japanese or Thai. */
function tokens(text){
  if(window.Intl&&Intl.Segmenter){
    try{if(!seg||segLang!==lang){seg=new Intl.Segmenter(lang||undefined,{granularity:'word'});segLang=lang}
      const out=[];for(const p of seg.segment(text)){const w=!!p.isWordLike&&/[\p{L}\p{N}]/u.test(p.segment);
        const last=out[out.length-1];if(!w&&last&&!last.word)last.s+=p.segment;else out.push({s:p.segment,word:w})}
      return out}catch(e){seg=null}
  }
  const out=[];let i=0;
  for(const m of text.matchAll(/[\p{L}\p{M}\p{N}]+(?:['’\-][\p{L}\p{M}\p{N}]+)*/gu)){
    if(m.index>i)out.push({s:text.slice(i,m.index),word:false});out.push({s:m[0],word:true});i=m.index+m[0].length}
  if(i<text.length)out.push({s:text.slice(i),word:false});
  return out;
}
const isKnown=w=>known.has(String(w||'').toLowerCase());

/* ---------- following the video ---------- */
/* Index of the last line that starts at or before t. */
function lineAt(t){let lo=0,hi=lines.length-1,r=0;
  while(lo<=hi){const m=(lo+hi)>>1;if(lines[m].t<=t+.05){r=m;lo=m+1}else hi=m-1}
  return r}
function follow(){if(!on||!lines.length)return;
  live=lineAt(NX.time||0);
  if(!pinned&&!hover&&!pop&&live!==shown)show(live,true);
  else syncNow()}
function syncNow(){if(!root)return;const away=shown!==live;E.now.hidden=!away;root.classList.toggle('lg-away',away)}
function goLive(){pinned=false;hover=false;exOpen=false;closePop(true);live=lineAt(NX.time||0);show(live,true)}
function pin(i){if(i<0||i>=lines.length)return;pinned=true;if(i!==shown){exOpen=false;show(i,false)}else syncNow()}

/* ---------- building the block ---------- */
function build(){
  root=h('div','lg');root.id='lg-root';
  const lbl=h('div','lbl');E.title=h('span');E.now=h('button','lg-now','now');E.now.type='button';E.now.hidden=true;
  E.now.onclick=goLive;lbl.append(E.title,E.now);
  E.lines=h('div','lg-lines');E.lines.id='lg-lines';E.lines.tabIndex=0;
  E.lines.setAttribute('role','group');E.lines.setAttribute('aria-label','Captions, line by line');
  E.lines.onmouseenter=()=>{hover=true};
  E.lines.onmouseleave=()=>{hover=false;follow()};
  E.lines.onkeydown=e=>{
    if(e.key==='ArrowUp'){e.preventDefault();closePop(true);pin(shown-1)}
    else if(e.key==='ArrowDown'){e.preventDefault();closePop(true);pin(shown+1)}
    else if(e.key==='Enter'&&e.target===E.lines){e.preventDefault();explain()}};
  const acts=h('div','lg-acts');
  E.exBtn=h('button','btn ghost lg-exb','Explain line');E.exBtn.type='button';E.exBtn.onclick=()=>exOpen?closeEx():explain();
  E.replay=h('button','lg-link','Replay line');E.replay.type='button';
  E.replay.onclick=()=>{const l=lines[shown];if(l)NX.post({type:'seek',t:l.t})};
  E.level=h('span','tag lg-level');
  acts.append(E.exBtn,E.replay,E.level);
  E.ex=h('div','lg-ex');E.ex.id='lg-ex';E.ex.hidden=true;
  E.voc=h('div','lg-voc');
  E.vocBtn=h('button','lg-voch');E.vocBtn.type='button';E.vocBtn.setAttribute('aria-expanded','false');
  E.vocBtn.append(h('span','lg-vocl','Vocabulary'),E.vocN=h('span','lg-vocn'),h('span','lg-vocx'));
  E.vocBtn.onclick=()=>{vocOpen=!vocOpen;if(vocOpen){vocItems=null;NX.send('lang.vocab',{lang})}drawVoc()};
  E.vlist=h('div','lg-vlist');E.vlist.hidden=true;
  E.voc.append(E.vocBtn,E.vlist);
  E.pop=h('div','lg-pop');E.pop.id='lg-pop';E.pop.hidden=true;
  root.append(lbl,E.lines,acts,E.ex,E.voc,E.pop);
  root.addEventListener('keydown',e=>{if(e.key!=='Escape')return;
    if(pop){e.preventDefault();e.stopPropagation();closePop()}
    else if(exOpen){e.preventDefault();e.stopPropagation();closeEx()}});
  slot.replaceChildren(root);
}
function teardown(){on=false;lines=[];shown=-1;pinned=hover=exOpen=vocOpen=false;pop=null;vocItems=null;root=null;
  clearTimeout(exTimer);clearTimeout(wdTimer);slot.replaceChildren()}

function lineRow(i,cls){const l=lines[i],row=h('div','lg-ln '+cls);
  if(!l){row.classList.add('lg-none');row.append(h('span','ts'),h('span','lg-tx','\u00a0'));return row}
  const ts=h('button','ts lg-ts',fmt(l.t));ts.type='button';
  ts.onclick=e=>{e.stopPropagation();closePop(true);pinned=false;exOpen=false;NX.post({type:'seek',t:l.t});show(i,false)};
  const tx=h('span','lg-tx');
  if(cls==='lg-cur'){
    for(const k of tokens(l.text)){
      if(!k.word){tx.append(k.s);continue}
      const w=h('span','lg-wd',k.s);w.setAttribute('role','button');w.tabIndex=0;
      if(isKnown(k.s))w.classList.add('lg-known');
      w.onclick=e=>{e.stopPropagation();lookup(k.s,w)};
      w.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();e.stopPropagation();lookup(k.s,w)}};
      tx.append(w)}
    row.onclick=()=>{if(String(getSelection()))return;if(pop){closePop();return}if(!exOpen)explain()};
  }else{tx.textContent=l.text;row.onclick=()=>{closePop(true);pin(i)}}
  row.append(ts,tx);return row}

/* Puts line i in the middle, with its neighbours dimmed above and below. */
function show(i,roll){if(!root||!lines.length)return;
  i=Math.max(0,Math.min(lines.length-1,i));const moved=i!==shown;shown=i;
  if(moved)closePop(true);
  E.lines.replaceChildren(lineRow(i-1,'lg-prev'),lineRow(i,'lg-cur'),lineRow(i+1,'lg-next'));
  if(roll&&moved){E.lines.classList.remove('lg-roll');void E.lines.offsetWidth;E.lines.classList.add('lg-roll')}
  drawEx();syncNow()}

/* ---------- explaining a line ---------- */
function explain(force){const l=lines[shown];if(!l)return;
  pinned=true;exOpen=true;closePop(true);
  const k=exKey(l.t),have=EX.get(k);
  if(force||!have||have.st==='err'){
    for(const [kk,v] of EX)if(v.st==='load')EX.delete(kk);   // Swift runs one explanation at a time
    EX.set(k,{st:'load'});
    NX.send('lang.explain',{t:l.t,text:l.text,prev:lines[shown-1]?.text||'',next:lines[shown+1]?.text||'',force:!!force});
    clearTimeout(exTimer);exTimer=setTimeout(()=>{const e=EX.get(k);if(e&&e.st==='load'){EX.set(k,{st:'err',err:'No answer yet. Check the AI settings and try again.'});drawEx()}},60000);
  }
  drawEx();syncNow()}
function closeEx(){exOpen=false;drawEx()}

function saveBtn(entry,line){const b=h('button','lg-sv');b.type='button';
  const mark=()=>{const s=isKnown(entry.lemma)||isKnown(entry.w);b.textContent=s?'Saved':'Save';b.classList.toggle('lg-done',s);b.disabled=s};
  mark();b._mark=mark;
  b.onclick=e=>{e.stopPropagation();if(b.disabled)return;b.textContent='Saving';b.disabled=true;
    NX.send('lang.save',{entry:{w:entry.w,lemma:entry.lemma,pos:entry.pos,meaning:entry.meaning,say:entry.say,example:line.text},t:line.t})};
  return b}
function entryHead(e){const hd=h('div','lg-eh');
  hd.append(h('b','lg-ew',e.w));
  if(e.lemma&&e.lemma.toLowerCase()!==String(e.w).toLowerCase())hd.append(h('span','lg-el',e.lemma));
  if(e.say)hd.append(h('span','lg-es','/'+e.say+'/'));
  if(e.pos)hd.append(h('span','lg-ep',e.pos));
  return hd}

function drawEx(){if(!root)return;const l=lines[shown],st=l&&EX.get(exKey(l.t));
  E.exBtn.textContent=exOpen?'Hide explanation':st&&st.st==='ok'?'Show explanation':'Explain line';
  E.exBtn.setAttribute('aria-expanded',exOpen?'true':'false');
  E.level.textContent=st&&st.st==='ok'&&/^[A-C][12]$/i.test(st.data.level||'')?st.data.level.toUpperCase():'';
  if(!exOpen||!st){E.ex.hidden=true;E.ex.replaceChildren();return}
  const was=E.ex.hidden;E.ex.hidden=false;E.ex.replaceChildren();
  if(was){E.ex.classList.remove('lg-in');void E.ex.offsetWidth;E.ex.classList.add('lg-in')}
  if(st.st==='load'){const t=h('div','think');t.append(h('i'),'Explaining this line…');
    const a=h('span','shim'),b=h('span','shim'),c=h('span','shim');b.style.width='82%';c.style.width='55%';
    const sk=h('div','lg-sk');sk.append(a,b,c);E.ex.append(t,sk);return}
  if(st.st==='err'){const er=h('div','lg-err');er.append(h('span',null,st.err||'Something went wrong.'),' ');
    const r=h('button','tsp','retry');r.type='button';r.onclick=()=>explain(true);er.append(r);E.ex.append(er);return}
  const d=st.data;
  E.ex.append(h('p','lg-tr',d.translation));
  if(d.literal)E.ex.append(h('p','lg-lit',d.literal));
  if(d.words&&d.words.length){const ws=h('div','lg-words');
    for(const w of d.words){const r=h('div','lg-w'),m=h('div','lg-wm');
      m.append(entryHead(w),h('div','lg-wdef',w.meaning));r.append(m,saveBtn(w,l));ws.append(r)}
    E.ex.append(ws)}
  if(d.grammar&&d.grammar.length){const g=h('div','lg-gr');g.append(h('div','lg-sub','Grammar'));
    for(const x of d.grammar){const p=h('p','lg-g');if(x.point)p.append(h('b',null,x.point),' ');p.append(x.note||'');g.append(p)}
    E.ex.append(g)}
  E.ex.scrollTop=0}

/* ---------- one word ---------- */
function lookup(w,el,force){const l=lines[shown];if(!l)return;
  if(pop&&pop.el===el&&!force){closePop();return}
  pinned=true;closePop(true);pop={w,t:l.t,el};el.classList.add('lg-sel');
  const k=wdKey(l.t,w);let st=WD.get(k);
  // The explanation may already hold this word: no second call needed.
  if(!st){const ex=EX.get(exKey(l.t)),hit=ex&&ex.st==='ok'&&(ex.data.words||[]).find(x=>String(x.w).toLowerCase()===w.toLowerCase());
    if(hit){st={st:'ok',entry:hit};WD.set(k,st)}}
  if(force||!st||st.st==='err'){
    for(const [kk,v] of WD)if(v.st==='load')WD.delete(kk);
    WD.set(k,{st:'load'});NX.send('lang.word',{w,line:l.text,t:l.t,force:!!force});
    clearTimeout(wdTimer);wdTimer=setTimeout(()=>{const e=WD.get(k);if(e&&e.st==='load'){WD.set(k,{st:'err',err:'No answer yet. Try again.'});drawPop()}},45000)}
  drawPop();syncNow()}
function closePop(quiet){if(!pop)return;pop.el.classList.remove('lg-sel');pop=null;if(root){E.pop.hidden=true;E.pop.replaceChildren()}if(!quiet)syncNow()}
function drawPop(){if(!root||!pop)return;const l=lines[shown],st=WD.get(wdKey(pop.t,pop.w));
  if(!l||!st){closePop();return}
  const fresh=E.pop.hidden;E.pop.hidden=false;E.pop.replaceChildren();
  const x=h('button','lg-px','×');x.type='button';x.setAttribute('aria-label','Close');x.onclick=()=>closePop();
  if(st.st==='load'){const t=h('div','think');t.append(h('i'),h('span',null,'Looking up '+pop.w+'…'));E.pop.append(t)}
  else if(st.st==='err'){const er=h('div','lg-err');er.append(h('span',null,st.err||'Something went wrong.'),' ');
    const r=h('button','tsp','retry');r.type='button';const w=pop.w,el=pop.el;r.onclick=()=>lookup(w,el,true);er.append(r);E.pop.append(er)}
  else{const e=st.entry;E.pop.append(entryHead(e),h('div','lg-wdef',e.meaning));
    const f=h('div','lg-pf');f.append(saveBtn(e,l));E.pop.append(f)}
  E.pop.append(x);
  // Anchor under the word, kept inside the block (offsets, so a running open animation can't skew it).
  const el=pop.el,pw=E.pop.offsetWidth,left=Math.max(0,Math.min(el.offsetLeft-10,root.offsetWidth-pw));
  E.pop.style.left=left+'px';E.pop.style.top=(el.offsetTop+el.offsetHeight+7)+'px';
  E.pop.style.setProperty('--lg-ax',Math.max(10,Math.min(pw-10,el.offsetLeft+Math.min(el.offsetWidth,60)/2-left))+'px');
  if(fresh){E.pop.classList.remove('lg-in');void E.pop.offsetWidth;E.pop.classList.add('lg-in')}}
document.addEventListener('mousedown',e=>{if(pop&&root&&!E.pop.contains(e.target)&&!pop.el.contains(e.target))closePop()});

/* ---------- vocabulary ---------- */
const vid=u=>{try{const x=new URL(u);return /(^|\.)youtube\.com$/.test(x.hostname)?x.searchParams.get('v')||'':''}catch(e){return ''}};
function refreshKnown(){if(!root)return;
  root.querySelectorAll('.lg-wd').forEach(w=>w.classList.toggle('lg-known',isKnown(w.textContent)));
  root.querySelectorAll('.lg-sv').forEach(b=>b._mark&&b._mark())}
function drawVoc(){if(!root)return;
  E.vocN.textContent=count?String(count):'';E.voc.classList.toggle('lg-open',vocOpen);
  E.vocBtn.setAttribute('aria-expanded',vocOpen?'true':'false');E.vlist.hidden=!vocOpen;
  E.vlist.replaceChildren();
  if(!vocOpen)return;
  if(!vocItems){const a=h('span','shim'),b=h('span','shim');b.style.width='60%';E.vlist.append(a,b);return}
  if(!vocItems.length){E.vlist.append(h('div','lg-vempty','Words you save from a line appear here, and in your flashcards.'));return}
  const here=NX.page?vid(NX.page.url):'';
  for(const it of vocItems){const r=h('div','lg-v'),m=h('div','lg-vm');
    const hd=h('div','lg-eh');hd.append(h('b','lg-ew',it.lemma||it.w));if(it.say)hd.append(h('span','lg-es','/'+it.say+'/'));
    m.append(hd,h('div','lg-wdef',it.meaning||''));
    const src=it.source||{},url=String(src.url||''),same=!!here&&vid(url)===here&&typeof src.t==='number';
    if(same||/^https:\/\//.test(url)){
      m.classList.add('lg-go');m.setAttribute('role','button');m.tabIndex=0;
      const go=()=>same?NX.post({type:'seek',t:src.t}):NX.post({type:'openurl',url});
      m.onclick=go;m.onkeydown=e=>{if(e.key==='Enter'){e.preventDefault();go()}};
      r.append(m,h('span','ts lg-vt',same?fmt(src.t):'open'))}
    else r.append(m);
    const rm=h('button','lg-rm','×');rm.type='button';rm.setAttribute('aria-label','Remove from vocabulary');
    rm.onclick=e=>{e.stopPropagation();known.delete(String(it.lemma||'').toLowerCase());known.delete(String(it.w||'').toLowerCase());
      NX.send('lang.forget',{lang:it.lang||lang,lemma:it.lemma||it.w});r.classList.add('lg-gone');refreshKnown()};
    r.append(rm);E.vlist.append(r)}}

/* ---------- Swift → panel ---------- */
NX.on('msg:lang.state',d=>{if(!d)return;
  if(d.note)NX.toast(String(d.note));
  if(!NX.page||(d.key&&d.key!==NX.page.key))return;
  if(!d.on||NX.page.kind!=='video'){teardown();return}
  const fresh=Array.isArray(d.lines)?d.lines.filter(Array.isArray).map(r=>({t:+r[0]||0,text:clean(r[1])})).filter(l=>l.text):null;
  if(fresh)lines=fresh;
  if(!lines.length){teardown();return}
  const was=on&&!!root;on=true;lang=String(d.lang||'');langName=String(d.langName||'');
  known=new Set((Array.isArray(d.known)?d.known:[]).map(s=>String(s).toLowerCase()));count=+d.count||0;
  if(!was){build();shown=-1;pinned=false;exOpen=false}
  E.title.textContent=(langName||'Captions')+', line by line';
  live=lineAt(NX.time||0);
  const keep=was&&pinned&&shown>=0?Math.min(shown,lines.length-1):live;shown=-1;show(keep,false);
  drawVoc();
  if(d.note&&!was){NX.tab('over');root.scrollIntoView({block:'nearest'})}});

NX.on('msg:lang.explained',d=>{if(!d||!NX.page)return;clearTimeout(exTimer);
  EX.set(exKey(d.t),d.ok&&d.data?{st:'ok',data:d.data}:{st:'err',err:String(d.err||'Something went wrong.')});
  if(EX.size>300)EX.delete(EX.keys().next().value);
  if(on&&lines[shown]&&lines[shown].t===d.t)drawEx()});

NX.on('msg:lang.worded',d=>{if(!d||!NX.page)return;clearTimeout(wdTimer);
  WD.set(wdKey(d.t,String(d.w||'')),d.ok&&d.entry?{st:'ok',entry:d.entry}:{st:'err',err:String(d.err||'Something went wrong.')});
  if(WD.size>300)WD.delete(WD.keys().next().value);
  if(pop&&pop.t===d.t&&pop.w.toLowerCase()===String(d.w||'').toLowerCase())drawPop()});

NX.on('msg:lang.saved',d=>{if(!d)return;
  if(!d.ok){NX.toast('Couldn’t save that word');refreshKnown();return}
  if(d.lang===lang||d.lang==null){for(const k of [d.w,d.lemma])if(k)known.add(String(k).toLowerCase());if(typeof d.count==='number')count=d.count}
  NX.toast(d.dup?'Already in your vocabulary':'Saved to vocabulary');
  refreshKnown();if(vocOpen)NX.send('lang.vocab',{lang});drawVoc()});

NX.on('msg:lang.vocablist',d=>{if(!d||!on||(d.lang||'')!==lang)return;
  vocItems=Array.isArray(d.items)?d.items:[];if(typeof d.count==='number')count=d.count;drawVoc()});

/* ---------- panel events ---------- */
NX.on('reset',()=>teardown());
NX.on('clear',()=>teardown());
NX.on('time',follow);

NX.cmd('Explain this line',()=>{
  if(!on||!lines.length){NX.toast(NX.page&&NX.page.kind==='video'?'Language mode is off for this video':'Language mode works on videos with captions');return}
  NX.tab('over');if(!pinned)show(lineAt(NX.time||0),false);explain();root.scrollIntoView({block:'nearest'})});
NX.cmd('Language mode',()=>NX.send('lang.toggle',{}));
})();
