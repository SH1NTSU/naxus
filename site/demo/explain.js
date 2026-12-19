/* Explain-on-select: the selection bar's Explain and Translate answer in a small card docked above the bar,
   streamed, without leaving the tab you are on or touching the chat. Swift side: Explain.swift. */
(()=>{ 'use strict';
const NX=window.NX;if(!NX)return;
const dock=NX.slot('dock');if(!dock)return;

const MODE={explain:'Explain',translate:'Translate',simpler:'Simpler',example:'Example'};
const MAX=6000;                       /* longest answer the card will hold */
/* one card at a time: st is ''|'empty'|'think'|'stream'|'done'|'error' */
let c={st:''},rid=0,raf=0,cardWait=0;

/* ---------- the card (built once; page and model text only go in via textContent / NX.md) ---------- */
const el=document.createElement('section');
el.id='ex-card';el.tabIndex=-1;el.hidden=true;el.setAttribute('aria-label','Explanation');
el.innerHTML=
  '<div class="ex-head"><span class="tag ex-mode"></span><q class="ex-q"></q>'+
  '<button class="ib ex-x" title="Close" aria-label="Close"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M6 6l12 12M18 6L6 18"/></svg></button></div>'+
  '<div class="ex-body"><div class="ex-ans" aria-live="polite"></div></div>'+
  '<div class="ex-acts">'+
    '<button data-a="simpler">Simpler</button><button data-a="example">Example</button><button data-a="ask">Ask more</button>'+
    '<button data-a="card">Make card</button><button data-a="save">Save</button><button data-a="copy">Copy</button></div>'+
  '<div class="ex-note" role="status"></div>';
dock.append(el);
const q=s=>el.querySelector(s),body=q('.ex-body'),ans=q('.ex-ans'),note=q('.ex-note');
const BTN={};for(const b of el.querySelectorAll('.ex-acts button'))BTN[b.dataset.a]=[b,b.textContent];

function draw(){
  el.hidden=!c.st;if(!c.st)return;
  el.dataset.st=c.st;
  q('.ex-mode').textContent=c.st==='empty'?'Selection':MODE[c.mode]||MODE.explain;
  q('.ex-q').textContent=c.text?'“'+c.text.replace(/\s+/g,' ')+'”':'';
  note.textContent=c.note||'';
  if(c.st==='empty')ans.innerHTML='<div class="ex-hint">Select some text on the page first. Then choose Explain or Translate in the bar that appears.</div>';
  else if(c.st==='think'){ans.innerHTML='<div class="think"><i></i><span></span></div>';ans.querySelector('span').textContent=c.where}
  else if(c.st==='error'){ans.innerHTML='<div class="ex-err"></div><button class="btn ghost ex-retry">Try again</button>';
    ans.querySelector('.ex-err').textContent=c.err;ans.querySelector('.ex-retry').onclick=()=>run(c.mode,c.text,c.prev)}
  else{ans.innerHTML=NX.md(c.ans);NX.bindTs(ans)}
  for(const a in BTN)BTN[a][0].textContent=(c.lbl&&c.lbl[a])||BTN[a][1];
}
function open(next){const was=!!c.st;c=next;draw();
  if(!was){el.classList.remove('ex-in');void el.offsetWidth;el.classList.add('ex-in')}
  body.scrollTop=0;el.focus({preventScroll:true})}
function close(){if(!c.st)return;if(c.st==='think'||c.st==='stream')NX.send('explain.cancel');
  const had=el.contains(document.activeElement);rid++;c={st:''};draw();if(had)NX.$('#in').focus()}

/* ---------- running ---------- */
function where(mode){const p=NX.page;
  if(mode==='translate')return 'Translating…';
  return p&&p.kind==='video'&&NX.status&&NX.status.tx==='ok'?'Reading the transcript around '+NX.fmt(NX.time)+'…':'Reading around your selection…'}
function run(mode,text,prev){text=String(text||'').trim();
  if(!text)return open({st:'empty'});
  const p=NX.page;rid++;
  open({st:'think',mode,text,prev:prev||'',ans:'',key:p?p.key:'',t:p&&p.kind==='video'?NX.time:null,where:where(mode)});
  NX.send('explain.run',{rid,mode,text:text.slice(0,4000),prev:(prev||'').slice(0,2000)})}

NX.on('msg:explain.delta',m=>{if(!m||m.rid!==rid||(c.st!=='think'&&c.st!=='stream')||typeof m.d!=='string')return;
  c.ans=(c.ans+m.d).slice(0,MAX);if(raf)return;
  raf=requestAnimationFrame(()=>{raf=0;if(c.st!=='think'&&c.st!=='stream')return;
    const stick=body.scrollHeight-body.scrollTop-body.clientHeight<24;c.st='stream';el.dataset.st='stream';
    ans.innerHTML=NX.md(c.ans);if(stick)body.scrollTop=body.scrollHeight})});
NX.on('msg:explain.done',m=>{if(!m||m.rid!==rid||!c.st)return;
  c.ans=String(m.text||c.ans).slice(0,MAX);c.st='done';const top=body.scrollTop;draw();body.scrollTop=top});
NX.on('msg:explain.error',m=>{if(!m||m.rid!==rid||!c.st)return;
  c.st='error';c.err=String(m.message||'Something went wrong.');draw()});
NX.on('msg:explain.saved',m=>{if(c.st!=='done'||!m)return;
  if(m.ok){label('save','Saved');say('Saved to '+String(m.name||'your note'))}else{label('save','');say(String(m.message||'Could not save.'))}});
NX.on('msg:cards.added',m=>{if(!cardWait||c.st!=='done')return;clearTimeout(cardWait);cardWait=0;
  label('card',m&&m.dup?'Already a card':m&&m.ok===false?'':'Added')});

/* ---------- follow-ups ---------- */
function label(a,t){c.lbl=Object.assign({},c.lbl,{[a]:t});draw()}
function say(t){c.note=t;draw()}
const plain=s=>s.replace(/\*\*(.+?)\*\*/g,'$1').replace(/`([^`]+)`/g,'$1').trim();
/* The card's front: a short selection is the term itself; for a long one, the term the answer put in bold. */
function front(){const t=c.text.replace(/\s+/g,' ');if(t.length<=90)return t;
  const b=/\*\*(.+?)\*\*/.exec(c.ans);return b?b[1]:t.slice(0,117)+'…'}
const ACT={
  simpler(){run('simpler',c.text,c.ans)},
  example(){run('example',c.text,c.ans)},
  ask(){const t=c.text.replace(/\s+/g,' '),s=t.length>300?t.slice(0,298)+'…':t;close();
    NX.ask('Tell me more about this passage: “'+s+'”. Go deeper than a definition: why it matters here and how it connects to the rest of the page.')},
  card(){if(c.lbl&&c.lbl.card)return;NX.addCard({front:front(),back:plain(c.ans).slice(0,600),kind:'term',t:c.t});
    label('card','Added');clearTimeout(cardWait);cardWait=setTimeout(()=>{cardWait=0},4000)},
  save(){if(c.lbl&&c.lbl.save)return;label('save','Saving…');NX.send('explain.save',{mode:c.mode,text:c.text.slice(0,4000),answer:c.ans})},
  copy(){NX.post({type:'copy',text:plain(c.ans)});label('copy','Copied');const mine=c;setTimeout(()=>{if(c===mine)label('copy','')},1600)},
};
q('.ex-acts').onclick=e=>{const b=e.target.closest('button');if(b&&c.st==='done'&&ACT[b.dataset.a])ACT[b.dataset.a]()};
q('.ex-x').onclick=close;

/* Esc closes the card instead of the panel while focus is in the card (or nowhere); typing goes on to the composer. */
document.addEventListener('keydown',e=>{if(!c.st||e.defaultPrevented)return;
  const a=document.activeElement,mine=el.contains(a);
  if(e.key==='Escape'){const k=NX.$('#kbar');if(k&&k.classList.contains('on'))return;
    if(mine||!a||a===document.body){e.preventDefault();e.stopPropagation();close()}}
  else if(a===el&&e.key.length===1&&!e.metaKey&&!e.ctrlKey&&!e.altKey)NX.$('#in').focus()},true);

/* ---------- wiring: the selection bar, ⌘K, page changes ---------- */
NX.selHandler=(a,text)=>{if(a!=='explain'&&a!=='translate')return false;run(a,text);return true};
const cmd=mode=>()=>run(mode,NX.page&&NX.page.sel);
NX.cmd('Explain selection',cmd('explain'));
NX.cmd('Translate selection',cmd('translate'));
/* A new selection leaves an answer in place until the user acts; it only replaces the "select first" hint. */
NX.on('sel',s=>{if(c.st==='empty'&&s)close()});
NX.on('reset',p=>{if(c.st&&(c.st==='empty'||!p||p.key!==c.key))close()});
NX.on('clear',close);
})();
