(() => {
  'use strict';
  const all=(selector)=>Array.from(document.querySelectorAll(selector));
  const el=(selector)=>document.querySelector(selector);
  const drawer=el('#pr-drawer');
  const dropdowns=all('.pr-drop');
  function closeExcept(keep) { for(const d of dropdowns) if(d!==keep)d.open=false; }
  el('[data-menu]').addEventListener('click',()=>{closeExcept();drawer.showModal()});
  el('[data-close]').addEventListener('click',()=>drawer.close());
  drawer.addEventListener('click',event=>{
    if(event.target.closest('a')||event.clientX>drawer.getBoundingClientRect().right)drawer.close();
  });
  document.addEventListener('click',e=>closeExcept(e.target.closest('a')?null:e.target.closest('.pr-drop')));
  document.addEventListener('focusin',e=>closeExcept(e.target.closest('.pr-drop')));
  document.addEventListener('keydown',event=>{
    if(event.key==='Escape'){
      const open=dropdowns.find(d=>d.open);
      if(open){open.querySelector('summary').focus();closeExcept()}
    }
  });
  const tools=el('.reader-tools');
  if(tools){
    const headings=all('.wrap .paper-content h2, .wrap main h2');
    if(headings.length){
      const picker=document.createElement('select');
      picker.setAttribute('aria-label','Jump to a section of this paper');
      picker.className='section-picker';
      picker.add(new Option('Sections',''));
      picker.add(new Option('Top of page','#main'));
      headings.forEach((heading,index)=>{
        if(!heading.id)heading.id='reader-section-'+index;
        picker.add(new Option(heading.textContent.trim(),'#'+heading.id));
      });
      picker.addEventListener('change',()=>{
        const id=picker.value.slice(1);
        if(!id)return;
        const target=document.getElementById(id);
        if(target){
          location.hash=id;
          target.tabIndex=-1;
          target.focus({preventScroll:true});
          target.scrollIntoView({block:'start'});
        }
        picker.value='';
      });
      tools.prepend(picker);
    }
  }
  const params=new URLSearchParams(location.search);
  const mainNav=el('.pr-head');
  document.addEventListener('keydown',e=>{
    if(e.key!=='/'||e.altKey||e.metaKey||e.ctrlKey||e.target.closest('input,textarea,select,[contenteditable]')||drawer.open)return;
    e.preventDefault();
    const search=el('#query');
    if(search){search.focus();search.select()}else mainNav.querySelector('.pr-search').click();
  });
  // The complete public text stays at its original URL. Only the homepage uses
  // compact sections. Journal guide and print retain the continuous copy.
  const homeJournal=el('.front .journal-text');
  if(homeJournal){
    const sections=all('.front .journal-body > section');
    const labels={latest:'All papers and abstracts',about:'About PRISM',scope:'Aims & scope',criteria:'What we publish',types:'Article types',review:'How peer review works',authors:'For authors',policies:'Ethics & integrity',editors:'Editorial board',issues:'Issues',submit:'Submission checklist'};
    const title=document.createElement('div');
    title.className='pr-bar';title.innerHTML='<h2>Journal contents</h2><a href="journal.html">Full guide →</a>';
    homeJournal.querySelector('.journal-body').prepend(title);
    const setSection=(section,flag)=>{
      section.classList.toggle('opened',flag);
      section.querySelector('.chapter-toggle').setAttribute('aria-expanded',String(flag));
    };
    const showLocation=()=>{
      const id=location.hash.slice(1);
      const target=document.getElementById(id);
      const selected=target?.closest('.front .journal-body > section');
      if(!selected)return;
      setSection(selected,true);
      requestAnimationFrame(()=>target.scrollIntoView({block:'start'}));
    };
    for(const [i,section] of sections.entries()){
      const part=document.createElement('div');
      part.className='chapter-text';part.id=section.id+'-content';
      while(section.firstChild)part.append(section.firstChild);
      const button=document.createElement('button');
      button.className='chapter-toggle';button.type='button';
      button.setAttribute('aria-controls',part.id);
      const number=document.createElement('span');
      number.textContent=i?String(i).padStart(2,'0'):'';
      number.setAttribute('aria-hidden','true');
      button.append(number,labels[section.id]);
      section.append(button,part);
      setSection(section,false);
      button.addEventListener('click',()=>{
        const expand=!section.classList.contains('opened');
        setSection(section,expand);
        if(expand)history.replaceState(history.state,'','#'+section.id);
        else if(location.hash==='#'+section.id)history.replaceState(history.state,'','#top');
        if(expand&&button.getBoundingClientRect().top>innerHeight*.52)section.scrollIntoView({block:'start'});
      });
    }
    homeJournal.classList.add('brief');
    showLocation();window.addEventListener('hashchange',showLocation);
    document.addEventListener('click',event=>{
      const link=event.target.closest('a[href^="#"]');
      if(link&&link.hash===location.hash)showLocation();
    });
    window.addEventListener('beforematch',e=>{
      const section=e.target.closest('.journal-body > section');if(section)setSection(section,true);
    });
  }

  const rail=el('.guide-page .rail-list');
  if(rail){
    // Keep the numbered navigation available even on narrow screens.
    const menu=rail.closest('.rail'),button=document.createElement('button');
    const toggle=open=>{
      button.setAttribute('aria-expanded',String(open));
      menu.classList.toggle('expanded',open);
      button.textContent=open?'Close contents ×':'Contents +';
    };
    button.className='guide-toggle';button.type='button';
    button.setAttribute('aria-controls',rail.id);toggle(false);
    rail.before(button);
    menu.classList.add('enhanced');
    button.addEventListener('click',()=>toggle(!menu.classList.contains('expanded')));
    document.addEventListener('click',e=>{
      if(menu.classList.contains('expanded')&&(!menu.contains(e.target)||e.target.closest('a')))toggle(false);
    });
    document.addEventListener('keydown',e=>{
      if(e.key==='Escape'&&menu.classList.contains('expanded')){toggle(false);button.focus()}
    });
    menu.addEventListener('focusout',e=>{if(!menu.contains(e.relatedTarget))toggle(false)});
  }
  const diagram=el('#review .fig-frame');
  if(diagram){
    diagram.id='review-diagram';
    const button=document.createElement('button');
    button.className='diagram-control';button.type='button';
    button.setAttribute('aria-controls',diagram.id);
    const zoom=on=>{
      diagram.classList.toggle('zoomed',on);
      diagram.tabIndex=on?0:-1;
      button.setAttribute('aria-pressed',String(on));
      button.textContent=on?'Fit diagram':'Enlarge diagram';
      if(on)diagram.focus({preventScroll:true});
    };
    button.addEventListener('click',()=>zoom(!diagram.classList.contains('zoomed')));
    zoom(false);
    diagram.after(button);
  }
  for(const [i,abstract] of all('.paper-abs').entries()){
    const toggle=document.createElement('button');
    toggle.className='abstract-toggle';
    toggle.type='button';
    abstract.id='abstract-'+(i+1);
    toggle.setAttribute('aria-controls',abstract.id);
    const expand=open=>{
      abstract.classList.toggle('abridged',!open);
      toggle.setAttribute('aria-expanded',String(open));
      toggle.textContent=open?'Show less −':document.body.classList.contains('review-list')?'Paper abstract +':'Full abstract +';
    };
    expand(false);
    toggle.addEventListener('click',()=>{
      expand(toggle.getAttribute('aria-expanded')==='false');
      if(toggle.getBoundingClientRect().top<0)abstract.scrollIntoView({block:'center'});
    });
    abstract.after(toggle);
  }
  const local=location.protocol==='file:';
  const key='prism.readinglist.v1';
  const known=all('[data-save]');
  let library=new Set();
  let sync=()=>{};
  const valid=id=>/^PRISM-(?:WP|1)-\d{3}$/.test(id);
  function load() {
    try { library=new Set(JSON.parse(localStorage.getItem(key)||'[]').filter(valid)); }
    catch { library=new Set() }
  }
  load();
  // Keep saved IDs available when opening an offline copy as local files.
  if(local&&params.has('list')){
    library=new Set(params.get('list').split(',').filter(valid));
    try{localStorage.setItem(key,JSON.stringify([...library]))}catch{}
  }
  const prefix=location.pathname.match(/\/(?:articles|working-papers)\//)?'../':'';
  function paint(){
    for(const button of known){
      const on=library.has(button.dataset.save);
      button.setAttribute('aria-pressed',String(on));
      button.title=on?'Remove from reading list':'Save to reading list';
      button.setAttribute('aria-label',button.title+' · '+button.dataset.save);
    }
    if(el('.bookmarks span'))el('.bookmarks span').textContent='('+library.size+')';
  }
  let timeout;
  function msg(s,link=true){
    el('.pr-msg')?.remove();
    clearTimeout(timeout);
    const box=document.createElement('div');
    box.setAttribute('role','status');box.className='pr-msg';box.textContent=s;
    if(link){
      const a=document.createElement('a');a.href=prefix+'archive.html?saved=1';a.textContent='View list';box.append(a);
    }
    document.body.append(box);
    timeout=setTimeout(()=>box.remove(),3800);
  }
  for(const btn of known)btn.addEventListener('click',()=>{
    const id=btn.dataset.save,added=!library.has(id);
    if(added)library.add(id);else library.delete(id);
    let saved=true;
    try{localStorage.setItem(key,JSON.stringify([...library]))}catch{saved=false}
    paint();sync();
    msg(!saved?'Reading list is temporary in this browser.':added?'Saved to reading list':'Removed from reading list',added);
  });
  paint();
  if(local){
    document.addEventListener('click',e=>{
      const a=e.target.closest('a[href]');
      if(!a||a.protocol!=='file:'||!a.pathname.endsWith('.html')||a.getAttribute('href').startsWith('#'))return;
      const target=new URL(a.href);
      if(library.size||params.has('list')||el('.save'))target.searchParams.set('list',[...library].join(','));
      a.href=target.href;
    },true);
  }
  window.addEventListener('pageshow',event=>{if(event.persisted){load();paint();sync()}});
  window.addEventListener('storage',event=>{if(event.key===key){load();paint();sync()}});
  const field=el('#field'),type=el('#type'),q=el('#query'),order=el('#sort'),star=el('.bookmarks');
  if(q&&field&&type&&order&&star){
    const rows=all('.result');
    const norm=s=>s.toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f]/g,'').replace(/[\u2010-\u2015]/g,'-');
    const fields=rows.map(row=>({row,title:row.querySelector('h2').textContent,index:norm(row.textContent+' '+row.dataset.content)}));
    function set(control,value){if([...control.options].some(o=>o.value===value))control.value=value}
    const tabs=all('[data-collection]');
    const rowInfo=rows.map(row=>({
      row,link:row.querySelector('h2 a'),cover:row.querySelector('.result-cover'),
      paper:row.querySelector('h2 a').getAttribute('href'),
      report:row.querySelector('a[href$="-review.html"]')?.getAttribute('href')
    }));
    el('.collection-select').hidden=true;
    const returning=performance.getEntriesByType('navigation')[0]?.type==='back_forward';
    const initial=new URLSearchParams(returning&&history.state?.archive!=null?history.state.archive:location.search);
    set(field,initial.get('field'));set(type,initial.get('type'));set(order,initial.get('sort'));
    q.value=initial.get('q')||'';
    let saved=initial.get('saved')==='1';
    const clearIssue=el('.issue-clear');
    let issue=initial.get('issue')||'';
    if(!rows.some(row=>row.dataset.issue===issue))issue='';
    if(issue&&!type.value)type.value='article';
    const out=el('.results');
    function updateTabs(){
      const reviewing=type.value==='review';
      for(const tab of tabs)tab.setAttribute('aria-pressed',String(tab.dataset.collection===type.value));

      document.body.classList.toggle('review-list',reviewing);
      const heading=saved?'Reading list':reviewing?'Signed reviews':'Research archive';
      el('.archive-top h1').textContent=issue?(saved?'Reading list · ':'')+'Vol. '+issue.replace('-',' No. '):heading;
      if(clearIssue)clearIssue.hidden=!issue;
      el('.review-help').hidden=!reviewing;
      for(const entry of rowInfo){
        const reveal=entry.row.querySelector('.abstract-toggle');
        if(reveal?.getAttribute('aria-expanded')==='false')reveal.textContent=reviewing?'Paper abstract +':'Full abstract +';
        const dest=reviewing&&entry.report?entry.report:entry.paper;
        entry.link.setAttribute('href',dest);
        if(entry.cover)entry.cover.setAttribute('href',dest);
      }
    }
    for(const tab of tabs)tab.addEventListener('click',()=>{
      type.value=tab.dataset.collection;sync();
    });
    sync=()=>{
      if(type.value!=='article')issue='';
      updateTabs();
      const tokens=norm(q.value.trim()).split(/\s+/);
      let count=0;
      const sorted=fields.slice().sort((a,b)=>order.value==='title'? a.title.localeCompare(b.title):(order.value==='old'?1:-1)*a.row.dataset.day.localeCompare(b.row.dataset.day));
      for(const {row,index} of sorted){
        const data=row.dataset;
        row.hidden=!((!issue||data.issue===issue)&&(!saved||library.has(data.id))&&(!field.value||data.field===field.value)&&(!type.value||type.value===data.kind||type.value==='review'&&data.review==='1')&&tokens.every(w=>index.includes(w)));
        if(!row.hidden)count++;
        out.append(row);
      }
      star.setAttribute('aria-pressed',String(saved));
      document.title=el('.archive-top h1').textContent+' | PRISM';
      const noun=type.value==='review'?'review':'paper';
      el('.pr-count').textContent=count+' '+noun+(count===1?'':'s');
      el('.empty').hidden=count!==0;
      const zero=saved&&!library.size;
      el('.empty h2').textContent=zero?'Your reading list is empty':'No matching papers';
      el('.empty p').textContent=zero?'Use the bookmark beside any paper to save it in this browser.':'Try another search term or choose a different collection.';
      {
        const next=new URL(location.href);next.search='';
        for(const [k,v] of Object.entries({q:q.value,field:field.value,type:type.value,issue,sort:order.value==='recent'?'':order.value,saved:saved?'1':''}))if(v)next.searchParams.set(k,v);
        const state={archive:next.search};
        if(local)history.replaceState(state,'');
        else history.replaceState(state,'',next.href);
      }
    };
    for(const select of [field,type,order])select.addEventListener('change',sync);
    clearIssue?.addEventListener('click',()=>{issue='';sync();el('[data-collection="article"]').focus({preventScroll:true})});
    q.addEventListener('input',sync);
    star.addEventListener('click',()=>{saved=!saved;sync()});
    for(const btn of all('.reset'))btn.addEventListener('click',()=>{q.value='';type.value='';field.value='';order.value='recent';saved=false;sync();q.focus()});
    sync();
    if(params.get('find')&&!q.value)q.focus({preventScroll:true});
  }
  if(document.body.classList.contains('front')){
    function redirect(){
      const name=location.hash.slice(1);
      if(document.getElementById(name))return;
      const legacy={archive:'archive.html',search:'archive.html?find=1',sections:'#scope',computation_math:'archive.html?field=computation',chemistry_materials:'archive.html?field=chemistry'};
      if(Object.hasOwn(legacy,name))location.replace(legacy[name]);
    }
    redirect();window.addEventListener('hashchange',redirect);
  }
})();
