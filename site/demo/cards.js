/* Flashcards: the Review tab. Swift (Cards.swift) owns the deck and the schedule and pushes `cards.state`;
   this file shows today's review, the cards proposed for a page, and one filtered page of the deck. */
(()=>{ 'use strict';
const view=NX.addTab('review','Review');
const KINDS={term:'term',qa:'question',fact:'fact',vocab:'vocab'};
const GRADES=['Again','Hard','Good','Easy'];

/* el('div.fc-x', {attrs}, ...children): text always goes in as text nodes, never as HTML */
function el(spec,attrs,...kids){const [tag,...cls]=spec.split('.');const e=document.createElement(tag||'div');if(cls.length)e.className=cls.join(' ');
  for(const k in attrs||{}){const v=attrs[k];if(k==='on')for(const ev in v)e.addEventListener(ev,v[ev]);else if(v!=null&&v!==false)e.setAttribute(k,v)}
  for(const c of kids.flat())if(c!=null&&c!==false&&c!==0)e.append(c);return e}
const plural=(n,w)=>n+' '+w+(n===1?'':'s');
/* a wait in days, the way the grade buttons and the deck say it */
function wait(d){return d<=0?'today':d===1?'tomorrow':d<14?d+' d':d<56?Math.round(d/7)+' wk':d<365?Math.round(d/30)+' mo':'1 yr'}
function when(d){if(d<=1)return'tomorrow';const x=new Date();x.setDate(x.getDate()+d);
  return d<7?'on '+x.toLocaleDateString(undefined,{weekday:'long'}):'on '+x.toLocaleDateString(undefined,{day:'numeric',month:'short'})}

let ST=null;            // last cards.state from Swift
let mode='home';        // home | session | done | making | proposal | error
let ses=null;           // the running review: {queue, total, done, missed, revealed, edit, fresh}
let sat={n:0,missed:0}; // what this sitting covered, across "Keep going"
let prop=null;          // proposed cards: {cards:[{front,back,kind,t,keep,edit}], from, upTo, video}
let making={};          // what Swift said it is reading while the model writes
let errText='';
let openId=null,editId=null,query='',srcKey='',qTimer=0;

const today=el('div',{id:'fc-today'}),deck=el('div',{id:'fc-deck'});
const counts=el('span.ts'),rowsEl=el('div',{id:'fc-rows'}),moreEl=el('div.more'),
  qIn=el('input',{id:'fc-q',type:'search',placeholder:'Search cards',spellcheck:'false',autocomplete:'off','aria-label':'Search cards'}),
  srcSel=el('select',{id:'fc-src','aria-label':'Filter by page'}),
  expBtn=el('button.fc-lnk',{title:'Copy the cards listed here as “question :: answer” lines',on:{click:()=>NX.send('cards.export',{})}},'Copy as Markdown');
deck.append(el('div.lbl',null,'Deck',counts),el('div.fc-tools',null,qIn,el('label.fc-pick',null,srcSel),expBtn),rowsEl,moreEl);
view.append(today,deck);

const list=()=>NX.send('cards.list',{query,key:srcKey});
qIn.addEventListener('input',()=>{query=qIn.value;clearTimeout(qTimer);qTimer=setTimeout(list,120)});
srcSel.addEventListener('change',()=>{srcKey=srcSel.value;openId=editId=null;list()});

/* ---------- shared bits ---------- */
function srcLink(c){if(!c.title&&!c.url)return null;
  const label=(c.title||'Source')+(c.t!=null?' · '+NX.fmt(c.t):'');
  if(c.here&&c.t!=null)return el('button.fc-src',{title:'Play this moment',on:{click:e=>{e.stopPropagation();NX.post({type:'seek',t:c.t})}}},label);
  if(/^https:\/\//.test(c.url||''))return el('button.fc-src',{title:'Open the page'+(c.t!=null?' at this moment':''),on:{click:e=>{e.stopPropagation();NX.post({type:'openurl',url:c.url})}}},label);
  return el('span.fc-src.fc-flat',null,label)}
/* delete asks once more on the same button, and forgets the question when the pointer leaves */
function delBtn(fn){const b=el('button.fc-lnk',{on:{click:e=>{e.stopPropagation();if(b.dataset.sure){fn()}else{b.dataset.sure='1';b.textContent='Delete this card?';b.classList.add('fc-warn')}},
  mouseleave:()=>{delete b.dataset.sure;b.textContent='Delete';b.classList.remove('fc-warn')}}},'Delete');return b}
function editForm(c,onSave,onCancel){
  const f=el('textarea',{rows:2,maxlength:300,'aria-label':'Question'}),b=el('textarea',{rows:3,maxlength:800,'aria-label':'Answer'});f.value=c.front;b.value=c.back;
  const save=()=>{if(!f.value.trim()||!b.value.trim())return NX.toast('A card needs a question and an answer');onSave(f.value.trim(),b.value.trim())};
  const form=el('div.fc-edit',{on:{click:e=>e.stopPropagation(),keydown:e=>{if(e.key==='Enter'&&e.metaKey){e.preventDefault();e.stopPropagation();save()}}}},
    el('label',null,'Question',f),el('label',null,'Answer',b),
    el('div.fc-acts',null,el('button.btn',{on:{click:save}},'Save'),el('button.btn.ghost',{on:{click:onCancel}},'Cancel')));
  setTimeout(()=>f.focus(),0);return form}
function makeBtns(big){const p=ST&&ST.page;if(!p)return[];
  return[el(big?'button.btn':'button.fc-lnk',{on:{click:()=>make()}},'Make cards from this '+(p.video?'video':'page')),
    p.terms>0&&el(big?'button.btn.ghost':'button.fc-lnk',{title:'No AI call: the terms Naxus already explained here',on:{click:()=>make('terms')}},'Add '+(p.terms===1?'its term':'its '+p.terms+' terms'))]}

/* ---------- today ---------- */
function week(){const w=ST.week||[];return el('div.fc-week',{'aria-hidden':'true'},w.map((on,i)=>{const d=new Date();d.setDate(d.getDate()-(w.length-1-i));
  return el('span'+(on?'.fc-on':'')+(i===w.length-1?'.fc-now':''),null,el('i'),d.toLocaleDateString(undefined,{weekday:'narrow'}))}))}
function nextLine(){const n=ST.next;return n?'Next review '+when(n.in)+', '+plural(n.n,'card')+'.':''}
function moreBtn(){const n=Math.min(ST.counts.waiting,ST.daily);return n>0&&el('button.btn.ghost',{on:{click:()=>NX.send('cards.more',{})}},'Learn '+n+' more new '+(n===1?'card':'cards'))}

function renderHome(){const c=ST.counts;today.replaceChildren();
  if(!c.total){today.append(el('div.fc-empty',null,
    el('p',null,'Cards turn what you watch and read into things you still know next month: a few questions a day, each asked just before you would forget it.'),
    ST.page?el('div.fc-acts',null,makeBtns(true)):el('div.fc-sub',null,'Open a page or a video to make the first ones.')));return}
  today.append(el('div.lbl',null,'Today',el('span.ts',null,ST.streak>0?plural(ST.streak,'day')+' in a row':'')));
  const box=el('div.fc-sum');
  if(c.due){const parts=[c.reviews&&plural(c.reviews,'review'),c.fresh&&c.fresh+' new'].filter(Boolean).join(' and '),n=Math.min(c.due,ST.daily);
    box.append(el('div.fc-big',null,el('mark',null,String(c.due)),c.due===1?' card due today':' cards due today'),
      el('div.fc-sub',null,parts+'.'+(c.due>n?' Today’s review is the first '+n+'.':'')),
      el('div.fc-acts',null,el('button.btn',{on:{click:start}},'Start review'),el('span.fc-hint',null,'about '+Math.max(1,Math.round(n*.3))+' min')))}
  else{const b=moreBtn();
    box.append(el('div.fc-big',null,(ST.week||[])[6]?'Done for today':'Nothing due today'),el('div.fc-sub',null,nextLine()),b&&el('div.fc-acts',null,b))}
  today.append(box);
  const mk=makeBtns(false).filter(Boolean);if(mk.length)today.append(el('div.fc-mk',null,mk))}

/* ---------- review session ---------- */
function start(){if(!ST||!ST.due.length)return;const q=ST.due.slice(0,ST.daily).map(c=>Object.assign({},c));
  ses={queue:q,total:q.length,done:0,missed:new Set(),revealed:false,edit:false,fresh:true};mode='session';render();focusCard()}
function end(){sat={n:0,missed:0};ses=null;mode='home';render()}
function finish(){sat.n+=ses.done;sat.missed+=ses.missed.size;ses=null;if(sat.n){mode='done';render()}else end()}
function reveal(){if(!ses||ses.revealed||ses.edit)return;ses.revealed=true;renderSession();focusCard()}
function step(){ses.revealed=false;ses.fresh=true;if(!ses.queue.length)finish();else{renderSession();focusCard()}}
function grade(g){if(!ses||!ses.revealed||ses.edit)return;const c=ses.queue.shift();NX.send('cards.grade',{id:c.id,grade:g});
  if(g===1){ses.missed.add(c.id);c.next=[0,1,2,4];ses.queue.push(c)}
  else{ses.done++;
    /* Swift's fresh state is a moment away: take the card out of today's count now so nothing flickers */
    if(ST){const i=ST.due.findIndex(x=>x.id===c.id);if(i>=0){ST.due.splice(i,1);ST.counts.due=Math.max(0,ST.counts.due-1);NX.tabBadge('review',ST.counts.due||'')}}}
  step()}
function focusCard(){const c=view.querySelector('.fc-card');if(c&&mode==='session'&&view.classList.contains('on'))c.focus({preventScroll:true})}

function renderSession(){const c=ses.queue[0];today.replaceChildren();
  const bar=el('div.fc-bar',null,el('span.ts',null,Math.min(ses.total,ses.done+1)+' / '+ses.total),el('span.fc-prog',null,el('i',{style:'width:'+Math.round(ses.done/ses.total*100)+'%'})),
    el('button.fc-lnk',{on:{click:finish}},'End'));
  if(ses.edit){today.append(bar,editForm(c,(front,back)=>NX.send('cards.edit',{id:c.id,front,back}),()=>{ses.edit=false;renderSession();focusCard()}));return}
  const card=el('div.fc-card'+(ses.fresh?'.fc-in':'')+(ses.revealed?'.fc-shown':''),{tabindex:'0',on:{click:reveal}},
    el('div.fc-kind',null,el('span.tag',{'data-fk':c.kind},KINDS[c.kind]||'card'),c.isNew&&!ses.missed.has(c.id)&&el('span.fc-new',null,'new'),ses.missed.has(c.id)&&el('span.fc-new',null,'again')),
    el('div.fc-front',null,c.front),
    ses.revealed?el('div.fc-back',null,c.back):el('button.fc-show',{on:{click:e=>{e.stopPropagation();reveal();focusCard()}}},'Show answer',el('kbd',null,'space')));
  ses.fresh=false;
  today.append(bar,card);
  if(ses.revealed)today.append(el('div.fc-grades',null,GRADES.map((g,i)=>el('button',{'data-g':i+1,on:{click:()=>grade(i+1)}},el('b',null,g),el('span',null,wait((c.next||[])[i]||0)),el('kbd',null,String(i+1))))));
  today.append(el('div.fc-meta',null,srcLink(c),el('span.fc-sp'),el('button.fc-lnk',{on:{click:()=>{ses.edit=true;renderSession()}}},'Edit'),
    delBtn(()=>{NX.send('cards.delete',{id:c.id});ses.queue.shift();ses.total--;step()})))}

function renderDone(){const left=ST.counts.due,ok=sat.n-sat.missed;
  today.replaceChildren(el('div.fc-done',null,
    el('div.fc-big',null,el('mark',null,left?'Session done':'Done for today')),
    el('div.fc-sub',null,plural(sat.n,'card')+' reviewed'+(sat.missed?', '+ok+' remembered first time':sat.n>1?', all remembered first time':'')+'.'),
    el('div.fc-streak',null,week(),el('span.ts',null,plural(Math.max(1,ST.streak),'day')+' in a row')),
    el('div.fc-sub',null,left?plural(left,'more card')+' due today.':nextLine()),
    el('div.fc-acts',null,left>0&&el('button.btn',{on:{click:start}},'Keep going'),!left&&moreBtn(),
      el('button.btn.ghost',{on:{click:end}},left?'Stop here':'Back to the deck'))))}

/* ---------- making cards ---------- */
function make(from){if(!NX.page)return NX.toast('Open a page or video first');
  making={};prop=null;ses=null;mode='making';NX.send('cards.make',from?{from}:{});render()}
function home(){prop=null;mode='home';render()}
function renderMaking(){today.replaceChildren(el('div.lbl',null,'Proposed cards'),
  el('div.think',null,el('i'),making.upTo!=null?'Writing cards from what you have watched so far, up to '+NX.fmt(making.upTo)+'…':'Writing cards from this '+(NX.page&&NX.page.kind==='video'?'video':'page')+'…'),
  el('div.fc-skel',null,[82,64,74].map(w=>el('div',null,el('span.shim',{style:'width:'+w+'%'}),el('span.shim',{style:'width:'+(w-36)+'%'})))),
  el('div.fc-acts',null,el('button.btn.ghost',{on:{click:()=>{NX.send('cards.cancel',{});home()}}},'Cancel')))}
function renderError(){today.replaceChildren(el('div.lbl',null,'Making cards'),el('div.fc-err',null,errText),
  el('div.fc-acts',null,el('button.btn',{on:{click:()=>make()}},'Try again'),el('button.btn.ghost',{on:{click:home}},'Back')))}
function renderProposal(){const n=prop.cards.filter(c=>c.keep).length;
  const from=prop.from==='terms'?'From the terms Naxus explained on this page.':prop.upTo!=null?'From what you have watched so far, up to '+NX.fmt(prop.upTo)+'.':'From the whole '+(prop.video?'video':'page')+'.';
  const flip=(c,i)=>{c.keep=!c.keep;renderProposal();const x=today.querySelectorAll('.fc-p')[i];if(x)x.focus({preventScroll:true})};
  today.replaceChildren(el('div.lbl',null,'Proposed cards',el('span.ts',null,n+' of '+prop.cards.length)),
    el('div.fc-sub.fc-from',null,from+' Click a card to leave it out.'),
    el('div.fc-props',null,prop.cards.map((c,i)=>c.edit
      ?el('div.fc-p.fc-editing',null,editForm(c,(f,b)=>{c.front=f;c.back=b;c.edit=false;c.keep=true;renderProposal()},()=>{c.edit=false;renderProposal()}))
      :el('div.fc-p'+(c.keep?'':'.fc-off'),{role:'checkbox','aria-checked':String(c.keep),tabindex:'0',
          on:{click:()=>flip(c,i),keydown:e=>{if((e.key===' '||e.key==='Enter')&&e.target===e.currentTarget){e.preventDefault();flip(c,i)}}}},
        el('span.fc-ck'),
        el('div.fc-pb',null,el('div.fc-q',null,c.front),el('div.fc-a',null,c.back),
          el('div.fc-pm',null,el('span.tag',{'data-fk':c.kind},KINDS[c.kind]||'card'),c.t!=null&&el('span.ts',null,NX.fmt(c.t)),
            el('button.fc-lnk',{on:{click:e=>{e.stopPropagation();c.edit=true;renderProposal()}}},'Edit')))))),
    el('div.fc-acts.fc-stick',null,
      el('button.btn',{disabled:n?null:'',on:{click:()=>{NX.send('cards.confirm',{cards:prop.cards.filter(c=>c.keep).map(({front,back,kind,t})=>t!=null?{front,back,kind,t}:{front,back,kind})});home()}}},n?'Add '+plural(n,'card'):'No cards kept'),
      el('button.btn.ghost',{on:{click:home}},'Discard')))}

/* ---------- deck ---------- */
function renderDeck(){const c=ST.counts,d=ST.deck;
  deck.hidden=!c.total||mode!=='home';if(deck.hidden)return;
  counts.textContent=[plural(c.total,'card'),c.due+' due',c.new+' new',c.learned+' learned'].join(' · ');
  counts.title='Learned: remembered with three weeks or more between reviews';
  if(document.activeElement!==srcSel){srcSel.replaceChildren(el('option',{value:''},'All pages'),...ST.sources.map(s=>el('option',{value:s.key},(s.here?'This page':s.title||'Untitled')+' ('+s.n+')')));
    srcSel.value=srcKey;if(srcSel.value!==srcKey){srcKey='';srcSel.value='';if(d.key)list()}}
  if(editId&&d.rows.some(r=>r.id===editId))return; // don't pull a form out from under the user
  editId=null;
  rowsEl.replaceChildren(...d.rows.map(r=>{const open=r.id===openId;
    const row=el('div.fc-row'+(open?'.fc-open':''),null,
      el('button.fc-rh',{'aria-expanded':String(open),on:{click:()=>{openId=open?null:r.id;renderDeck()}}},el('span.fc-rf',null,r.front),
        el('span.ts'+(r.st==='due'?'.fc-due':''),null,r.st==='new'?'new':r.st==='due'?'due':wait(r.in))));
    if(open)row.append(el('div.fc-rb',null,el('div.fc-back',null,r.back),
      el('div.fc-meta',null,srcLink(r),el('span.fc-sp'),
        el('button.fc-lnk',{on:{click:()=>{editId=r.id;row.querySelector('.fc-rb').replaceWith(editForm(r,(front,back)=>NX.send('cards.edit',{id:r.id,front,back}),()=>{editId=null;renderDeck()}))}}},'Edit'),
        delBtn(()=>{openId=null;NX.send('cards.delete',{id:r.id})}))));
    return row}));
  if(!d.rows.length)rowsEl.append(el('div.empty',null,d.query?'No card matches “'+d.query+'”.':'No cards here.'));
  moreEl.textContent=d.matched>d.rows.length?'Showing the newest '+d.rows.length+' of '+d.matched.toLocaleString()+'. Search to find the rest.':'';
  moreEl.hidden=!moreEl.textContent}

function render(){if(!ST){today.replaceChildren(el('div.lbl',null,'Today'),el('span.shim',{style:'width:55%'}),el('span.shim',{style:'width:35%'}));deck.hidden=true;return}
  ({home:renderHome,session:renderSession,done:renderDone,making:renderMaking,proposal:renderProposal,error:renderError})[mode]();
  renderDeck()}

/* ---------- Swift → panel ---------- */
NX.on('msg:cards.state',s=>{ST=s;NX.tabBadge('review',s.counts.due||'');
  if(mode==='session'&&ses){ /* fresh intervals for the cards still in the queue; the card on screen is left alone */
    const m=new Map(s.due.map(c=>[c.id,c]));ses.queue.forEach(c=>{const n=m.get(c.id);if(n){c.next=n.next;c.here=n.here}});return}
  if(mode==='proposal'&&prop&&prop.cards.some(c=>c.edit))return;
  render()});
NX.on('msg:cards.added',r=>NX.toast(r.ok?'Card added':r.dup?'Already in your cards':'Nothing to add'));
NX.on('msg:cards.making',m=>{making=m||{};if(mode==='making')render()});
NX.on('msg:cards.proposed',r=>{if(mode!=='making')return;
  if(!r.ok){errText=r.err||'Couldn’t make cards. Try again.';mode='error';render();return}
  prop={cards:(r.cards||[]).map(c=>({front:String(c.front||''),back:String(c.back||''),kind:c.kind,t:typeof c.t==='number'?c.t:null,keep:true,edit:false})),from:r.from,upTo:r.upTo,video:!!r.video};
  mode='proposal';render();today.querySelector('.fc-props').classList.add('fc-in');view.scrollTop=0});
NX.on('msg:cards.confirmed',r=>NX.toast(r.added?'Added '+plural(r.added,'card')+(r.dup?', '+r.dup+' already there':''):r.dup?'Already in your cards':'Nothing to add'));
NX.on('msg:cards.exported',r=>NX.toast(r.n?'Copied '+plural(r.n,'card')+' as Markdown':'No cards to copy'));
NX.on('msg:cards.edited',r=>{if(!r.ok)return NX.toast(r.dup?'Another card already asks that':'A card needs a question and an answer');
  if(ses){const c=ses.queue.find(x=>x.id===r.id);if(c){c.front=r.front;c.back=r.back}
    if(ses.edit&&ses.queue[0]&&ses.queue[0].id===r.id){ses.edit=false;renderSession();focusCard()}}
  if(editId===r.id){editId=null;if(ST)renderDeck()}});

/* ---------- keys: only for a running review, with this tab in front and no text field in focus ---------- */
document.addEventListener('keydown',e=>{if(mode!=='session'||!ses||ses.edit||!view.classList.contains('on'))return;
  if(e.metaKey||e.ctrlKey||e.altKey||e.isComposing||NX.$('#kbar').classList.contains('on'))return;
  const t=e.target,tag=t&&t.tagName;if(tag==='INPUT'||tag==='TEXTAREA'||tag==='SELECT'||(t&&t.isContentEditable))return;
  if(e.key===' '||e.key==='Enter'){if(tag==='BUTTON')return;e.preventDefault();reveal()}
  else if(ses.revealed&&/^[1-4]$/.test(e.key)){e.preventDefault();grade(+e.key)}});
/* the panel puts the caret in the composer when it opens: a running review takes the keys back */
NX.on('tab',id=>{if(id==='review')setTimeout(focusCard,0)});
NX.on('open',o=>{if(o)setTimeout(focusCard,90)});

NX.cmd('Make flashcards',()=>{NX.tab('review');make()});
NX.cmd('Review due cards',()=>{NX.tab('review');if(mode==='home'||mode==='done')start()});

render();list();
})();
