/* Verify: a sourced verdict on every claim moment, on the selection, or on all claims of the page in one go.
   Swift (Verify.swift) does the lookup and the judging; this file keeps one state per claim and draws it. */
(()=>{ 'use strict';
const TAG={supported:'Supported',disputed:'Disputed',false:'False',unclear:'Unclear'};
const NOSRC={off:'Wikipedia lookup is off. From the model’s general knowledge.',
  failed:'Couldn’t reach Wikipedia. From the model’s general knowledge.',
  found:'Wikipedia didn’t cover this. From the model’s general knowledge.',
  none:'No sources found. From the model’s general knowledge.'};
const TIMEOUT=90000;

/* One state per claim, keyed by page key + moment name (or "sel:" + text), so it survives the feed being rebuilt. */
const V=new Map();
let feed=null,shown=[],seq=0,all=null,lastPage='';

const pk=()=>NX.page?String(NX.page.key||NX.page.url||''):'';
const el=(tag,cls,text)=>{const e=document.createElement(tag);if(cls)e.className=cls;if(text!=null)e.textContent=text;return e};
const btn=(cls,text,fn)=>{const b=el('button',cls,text);b.type='button';b.onclick=e=>{e.stopPropagation();fn(b)};return b};
const clip=(s,n)=>s.length>n?s.slice(0,n-1)+'…':s;
const spinner=()=>{const s=el('span','think vf-run');s.append(el('i'));return s};

function state(k,init){const key=pk()+'\n'+k;let s=V.get(key);
  if(!s){s=Object.assign({page:pk(),k,st:'idle',claim:'',context:'',t:null,open:false,sel:false},init);V.set(key,s)}
  return s}
/* The claim itself is the one-line text ("Claim: …"); the name is often just a label for it. */
function forMoment(m){const name=String(m.name||''),short=String(m.short||'').replace(/^\s*claim\s*:\s*/i,'').trim();
  const s=state(name);
  s.claim=short||name;s.context=[short&&name,m.long].filter(Boolean).join('. ');s.t=typeof m.t==='number'?m.t:null;
  return s}

/* ---------- talking to Swift ---------- */
function run(s,force){
  clearTimeout(s.timer);
  s.st='run';s.id='vf'+(++seq)+'-'+Date.now().toString(36);s.stage=NX.prefs.verifyWeb===false?'judge':'search';s.n=0;s.msg='';
  s.timer=setTimeout(()=>{if(s.st!=='run')return;NX.send('verify.cancel',{id:s.id});s.st='err';s.msg='That took too long. Try again.';settled(s)},TIMEOUT);
  const m={id:s.id,claim:s.claim,context:s.context,key:s.k,force:!!force};if(s.t!=null)m.t=s.t;
  NX.send('verify.run',m);paint(s)}
function stop(s){if(s.st!=='run')return;clearTimeout(s.timer);NX.send('verify.cancel',{id:s.id});s.st=s.res?'done':'idle';paint(s)}
const byId=id=>{for(const s of V.values())if(s.st==='run'&&s.id===id)return s;return null};

/* Whatever Swift sends is shaped here once, so drawing never has to doubt a field. */
function clean(d){d=d||{};const str=(x,n)=>typeof x==='string'?clip(x.trim(),n):'';
  return {verdict:TAG[d.verdict]?d.verdict:'unclear',confidence:['high','medium','low'].includes(d.confidence)?d.confidence:'low',
    why:str(d.why,800),settle:str(d.settle,500),basis:d.basis==='sources'?'sources':'model',lookup:NOSRC[d.lookup]?d.lookup:'none',
    sources:(Array.isArray(d.sources)?d.sources:[]).filter(x=>x&&typeof x.url==='string'&&/^https:\/\//i.test(x.url)).slice(0,6)
      .map(x=>({title:str(x.title,120)||'Wikipedia',url:x.url,host:str(x.host,60)}))}}

NX.on('msg:verify.stage',d=>{const s=d&&byId(d.id);if(!s)return;s.stage=d.stage;s.n=+d.n||0;
  for(const t of document.querySelectorAll('.vf-think span'))if(t.parentNode.dataset.vfId===s.id)t.textContent=stageText(s)});
NX.on('msg:verify.result',d=>{const s=d&&byId(d.id);if(!s)return;s.st='done';s.res=clean(d);s.carded=false;settled(s)});
NX.on('msg:verify.error',d=>{const s=d&&byId(d.id);if(!s)return;s.st='err';s.msg=typeof d.message==='string'&&d.message?d.message:'The check failed.';settled(s)});
/* Verdicts Swift kept for this page (the panel was reloaded, or the page reopened). */
NX.on('msg:verify.cache',d=>{if(!d||d.page!==pk()||!Array.isArray(d.results))return;
  for(const r of d.results){if(!r||typeof r.key!=='string')continue;
    const sel=r.key.startsWith('sel:'),s=state(r.key,{sel,at:0,claim:typeof r.claim==='string'?r.claim:''});
    if(s.st==='idle'){s.st='done';s.res=clean(r)}}
  paintFeed();paintSels()});

function settled(s){clearTimeout(s.timer);paint(s);if(all&&all.cur===s)next()}

/* ---------- drawing ---------- */
const stageText=s=>s.stage==='read'?'Reading '+(s.n>1?s.n+' Wikipedia articles':'a Wikipedia article')+'…':s.stage==='judge'?'Weighing the claim…':'Searching Wikipedia…';
const verdictTag=r=>{const t=el('span','tag vf-tag',TAG[r.verdict]);t.dataset.vf=r.verdict;return t};

/* The verdict block: thinking, the verdict with its reason and sources, or the error with a retry. */
function box(s){const b=el('div','vf-box vf-x');b.onclick=e=>e.stopPropagation();
  if(s.st==='run'){const t=el('div','think vf-think');t.dataset.vfId=s.id;t.append(el('i'),el('span','',stageText(s)));b.append(t);return b}
  if(s.st==='err'){b.dataset.vf='err';b.append(el('div','vf-err',s.msg));
    const a=el('div','vf-acts');a.append(btn('','Try again',()=>run(s,true)));b.append(a);return b}
  const r=s.res;b.dataset.vf=r.verdict;
  const h=el('div','vf-head');h.append(verdictTag(r),el('span','vf-conf',r.confidence+' confidence'));b.append(h);
  b.append(el('p','vf-why',r.why));
  if(r.settle){const p=el('p','vf-settle');p.append(el('i','','Would settle it: '),r.settle);b.append(p)}
  if(r.basis==='sources'&&r.sources.length){const l=el('div','vf-srcs');
    for(const x of r.sources){const o=btn('vf-s','',()=>{if(/^https:\/\//i.test(x.url))NX.post({type:'openurl',url:x.url})});
      o.title='Open in the browser';o.append(el('span','vf-st',x.title),el('span','vf-sh',x.host));l.append(o)}
    b.append(l)}
  else b.append(el('div','vf-note',NOSRC[r.lookup]));
  const a=el('div','vf-acts');
  a.append(btn('','Check again',()=>run(s,true)));
  const c=btn('',s.carded?'Card made':'Make card',o=>{if(s.carded)return;s.carded=true;o.textContent='Card made';o.disabled=true;
    const card={front:'Does this hold up? “'+clip(s.claim.replace(/^[“"]|[”"]$/g,''),240)+'”',
      back:TAG[r.verdict]+'. '+r.why+(r.basis==='sources'&&r.sources.length?' (Wikipedia: '+r.sources.map(x=>x.title).join(', ')+')':''),kind:'fact'};
    if(s.t!=null)card.t=s.t;NX.addCard(card)});
  c.disabled=!!s.carded;a.append(c);b.append(a);return b}

/* A claim moment in the feed: a quiet control in its header row, the verdict block in its body. */
function attach(ent,s){
  ent.querySelectorAll('.vf-x').forEach(e=>e.remove());
  const tag=ent.querySelector('.h .tag'),body=ent.querySelector('.body>div');if(!tag||!body)return;
  const go=()=>{s.open=true;ent.classList.add('open');run(s,s.st==='err')};
  let c;
  if(s.st==='run'){c=spinner();c.title='Checking'}
  else if(s.st==='done')c=verdictTag(s.res);
  else c=btn('vf-go'+(s.st==='err'?' vf-bad':''),s.st==='err'?'Retry':'Verify',go);
  c.classList.add('vf-x');tag.before(c);
  if(s.st!=='idle')body.append(box(s));
  ent.classList.toggle('open',!!s.open)}

const claimEnts=fn=>{if(!feed||!feed.isConnected)return;
  feed.querySelectorAll('.ent[data-i]').forEach(ent=>{const m=shown[+ent.dataset.i];if(m&&m.k==='check')fn(ent,m)})};
function paintFeed(){claimEnts((ent,m)=>attach(ent,forMoment(m)))}
function paint(s){if(s.page!==pk())return;if(s.sel)return paintSels();
  claimEnts((ent,m)=>{if(String(m.name||'')===s.k)attach(ent,s)})}

NX.on('moments',(f,list)=>{feed=f;shown=list||[];
  claimEnts((ent,m)=>{const s=forMoment(m);attach(ent,s);
    /* runs after the panel's own toggle, so the entry stays as the user left it when the feed is rebuilt */
    ent.addEventListener('click',()=>{s.open=ent.classList.contains('open')})})});

/* ---------- above the feed: verify-all progress and selection results ---------- */
const top=el('div'),allEl=el('div'),selsEl=el('div');top.id='vf-top';allEl.id='vf-all';selsEl.id='vf-sels';top.append(allEl,selsEl);
const feedEl=NX.$('#feed');if(feedEl)feedEl.before(top);
/* Bring the Moments heading and this block into view, without animation fighting the tab switch. */
function reveal(){NX.tab('over');const o=top.parentNode;if(!o)return;
  requestAnimationFrame(()=>{const y=Math.max(0,top.offsetTop-o.offsetTop-64),r=top.getBoundingClientRect(),v=o.getBoundingClientRect();
    if(r.top<v.top+40||r.bottom>v.bottom-40)o.scrollTop=y})}

function paintSels(){selsEl.textContent='';const p=pk();
  const list=[...V.values()].filter(s=>s.sel&&s.page===p&&!s.hidden&&s.st!=='idle').sort((a,b)=>b.at-a.at).slice(0,3);
  for(const s of list){const w=el('div','vf-sel'),h=el('div','vf-selh');
    h.append(el('span','vf-lbl','Selection'),btn('vf-go','Dismiss',()=>{stop(s);s.hidden=true;paintSels()}));
    w.append(h,el('q','vf-q',clip(s.claim,400)),box(s));selsEl.append(w)}}

function verifySelection(){const p=NX.page,text=p&&typeof p.sel==='string'?p.sel.replace(/\s+/g,' ').trim():'';
  if(!text)return NX.toast('Select some text first');
  const claim=clip(text,600),s=state('sel:'+claim,{sel:true});
  s.claim=claim;s.hidden=false;s.at=Date.now();if(typeof NX.time==='number'&&p.kind==='video')s.t=NX.time;
  if(s.st==='idle'||s.st==='err')run(s,s.st==='err');else paintSels();
  reveal()}

/* Verify all: one claim at a time, so there is no burst of AI calls and the verdicts land in order. */
function verifyAll(){const o=NX.overview;
  if(!NX.page||!o)return NX.toast('Nothing to verify yet');
  const list=(o.moments||[]).filter(m=>m&&m.k==='check').map(forMoment);
  if(!list.length)return NX.toast('No claims found on this page');
  if(all&&!all.done)return reveal();
  all={list,todo:list.filter(s=>s.st==='idle'||s.st==='err'),i:0,cur:null,done:false,stopped:false};
  reveal();next()}
function next(){if(!all||all.done)return;const s=all.todo[all.i];
  if(!s){all.done=true;all.cur=null;return paintAll()}
  all.i++;if(s.st==='done'||s.st==='run')return next();
  all.cur=s;paintAll();run(s,s.st==='err')}
function paintAll(){allEl.textContent='';if(!all)return;
  const row=el('div','vf-all'),n=all.todo.length;
  if(!all.done){
    row.append(spinner(),el('span','vf-allt','Checking claim '+all.i+' of '+n),
      btn('vf-go','Stop',()=>{const c=all.cur;all.done=true;all.stopped=true;all.cur=null;if(c)stop(c);paintAll()}));
    const bar=el('span','vf-bar'),fill=el('i');fill.style.width=Math.round((all.i-1)/n*100)+'%';bar.append(fill);row.append(bar)}
  else{const c={};let failed=0,checked=0;
    for(const s of all.list){if(s.st==='done'){checked++;c[s.res.verdict]=(c[s.res.verdict]||0)+1}else if(s.st==='err')failed++}
    row.append(el('span','vf-allt',(all.stopped?'Stopped. ':'')+checked+' of '+all.list.length+(all.list.length===1?' claim':' claims')+' checked'));
    for(const k of Object.keys(TAG))if(c[k]){const x=el('span','tag vf-tag',c[k]+' '+TAG[k]);x.dataset.vf=k;row.append(x)}
    if(failed){const x=el('span','tag vf-tag',failed+' failed');x.dataset.vf='err';row.append(x)}
    row.append(btn('vf-go','Dismiss',()=>{all=null;paintAll()}))}
  allEl.append(row)}

/* ---------- page changes ---------- */
/* A check belongs to its page: when the tab changes, Swift drops the running ones and so do we. */
function pageChanged(){const p=pk();if(p===lastPage)return;lastPage=p;
  for(const s of V.values())if(s.st==='run'){clearTimeout(s.timer);s.st=s.res?'done':'idle'}
  all=null;feed=null;shown=[];paintAll();paintSels()}
NX.on('reset',pageChanged);NX.on('clear',pageChanged);
lastPage=pk();

NX.cmd('Verify the main claims',verifyAll);
NX.cmd('Verify selection',verifySelection);
})();
