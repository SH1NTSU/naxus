/* Theme tokens shared by the panel and the Settings window. A theme is a small object; applyTheme() writes it to CSS variables.
   Keys are the names stored in prefs.json (and matched in Overlay.swift), so they stay stable; `label` is what people see. */
const THEMES={
 'Cursor Dark':{label:'Ink',scheme:'dark',bg:'#101216',s1:'#15181d',s2:'#1b1f25',s3:'#232830',line:'#252a32',line2:'#363c47',fg:'#ebe8e1',mut:'#9c9fa7',faint:'#646973',acc:'#f4cb4d',onacc:'#18140a',logo:'#000000',term:'#86b6ff',claim:'#ff8f7a',take:'#f4cb4d',ok:'#5ccb9a',hl:26,radius:10},
 'Light':{label:'Paper',scheme:'light',bg:'#f5f5f2',s1:'#ffffff',s2:'#ecece8',s3:'#e3e3de',line:'#dcdcd6',line2:'#c6c6bf',fg:'#1a1c20',mut:'#5f636b',faint:'#959aa2',acc:'#f2c230',onacc:'#1a1c20',logo:'#1a1c20',term:'#2f6fe0',claim:'#d2452a',take:'#8a6a00',ok:'#1f9d63',hl:62,radius:10},
 'Midnight Blue':{label:'Midnight',scheme:'dark',bg:'#0a0f1e',s1:'#0f1629',s2:'#141d36',s3:'#1a2542',line:'#1e2a4a',line2:'#2b3a63',fg:'#e6ecff',mut:'#8d9bc4',faint:'#5b6890',acc:'#7aa2ff',onacc:'#06102a',logo:'#0f1a3d',term:'#7fd6e8',claim:'#ff9db0',take:'#7aa2ff',ok:'#5ccb9a',hl:30,radius:10},
 'Terminal':{label:'Terminal',scheme:'dark',bg:'#050805',s1:'#0a0f0a',s2:'#0e150e',s3:'#131c13',line:'#1b2a1b',line2:'#274027',fg:'#b8f5b8',mut:'#6fae6f',faint:'#45683f',acc:'#4ade80',onacc:'#021002',logo:'#000000',term:'#7fe0d0',claim:'#f5d06b',take:'#4ade80',ok:'#4ade80',hl:22,radius:0,mono:true},
 'High Contrast':{label:'High Contrast',scheme:'dark',bg:'#000000',s1:'#000000',s2:'#0d0d0d',s3:'#1a1a1a',line:'#ffffff',line2:'#ffffff',fg:'#ffffff',mut:'#e0e0e0',faint:'#b0b0b0',acc:'#ffff00',onacc:'#000000',logo:'#000000',term:'#66ccff',claim:'#ff9966',take:'#ffff00',ok:'#66ff99',hl:34,radius:4},
};
const SANS='-apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,"Helvetica Neue",sans-serif';
const SERIF='ui-serif,"New York","Iowan Old Style","Charter",Georgia,serif';
const MONO='ui-monospace,"SF Mono","JetBrains Mono",Menlo,monospace';
function applyTheme(p){
  const t=Object.assign({},THEMES[p.theme]||THEMES['Cursor Dark']),r=document.documentElement.style;
  if(p.accent){t.acc=p.accent;t.onacc=lum(p.accent)>.5?'#000':'#fff';if(t.scheme==='dark')t.take=p.accent}
  if(typeof p.radius==='number'&&p.radius>=0)t.radius=p.radius;
  for(const k of ['bg','s1','s2','s3','line','line2','fg','mut','faint','acc','onacc','logo','term','claim','take','ok'])r.setProperty('--'+k,t[k]);
  r.setProperty('--hlmix',t.hl+'%');
  r.setProperty('--r',t.radius+'px');r.setProperty('--r2',Math.max(0,t.radius-3)+'px');r.setProperty('--r3',Math.round(t.radius*1.3)+'px');
  const dens={compact:'11px',comfortable:'16px',spacious:'21px'}[p.density]||'16px';r.setProperty('--pad',dens);
  const mono=t.mono&&!p.font;
  r.setProperty('--font',p.font?`"${p.font}",${SANS}`:mono?MONO:SANS);
  r.setProperty('--serif',mono?MONO:SERIF);
  document.documentElement.style.colorScheme=t.scheme;
  document.documentElement.dataset.theme=p.theme||'';
}
function lum(h){const n=parseInt(h.replace('#',''),16);const c=[n>>16&255,n>>8&255,n&255].map(v=>{v/=255;return v<=.03928?v/12.92:Math.pow((v+.055)/1.055,2.4)});return .2126*c[0]+.7152*c[1]+.0722*c[2]}
