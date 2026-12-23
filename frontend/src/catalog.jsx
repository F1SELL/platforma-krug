import React, { useEffect,useRef,useState,useSyncExternalStore } from 'react';
import {Plus,Search,ChevronDown,ChevronUp,ArrowUpRight,X,Shirt,Headphones,House,Dumbbell,BookOpen,Gamepad2,Music,Camera,Wrench,Backpack,Lamp,Bike,Leaf,Package} from 'lucide-react';
import {appPath,Action,conditions,Disclosure,field,Form,label,money,note,number,Pager,Photos,post,request,required,Result,select,amount,Status,Upload,useData,yesNo} from './ui.jsx';
import './catalog.css';

const cardFields = (categories) => [
  field('title','Название',{required:true,maxLength:200}),
  select('categoryId','Категория',categoryOptions(categories),{...required,as:'number'}),
  note('description','Описание',{required:true,maxLength:4000}),
  select('condition','Состояние',conditions,required),
  number('declaredValue','Оценка в баллах',amount),
];

const categoryIcons = {
  11:Shirt,12:Headphones,100:Shirt,101:Headphones,102:House,103:Dumbbell,
  104:BookOpen,105:Gamepad2,106:Music,107:Package,108:Shirt,109:Headphones,
  110:Lamp,111:Backpack,112:Shirt,113:Gamepad2,114:House,115:Bike,
  116:Backpack,117:Gamepad2,118:Dumbbell,119:House,120:Wrench,121:Shirt,
  122:BookOpen,123:Camera,124:Music,125:Dumbbell,126:BookOpen,127:Package,
  128:BookOpen,129:House,130:Leaf,131:Gamepad2,
};

function submittedForReview(item) {
  return item.submitted_for_review ?? (Object.hasOwn(item,'moderation_comment')
    ? item.availability_status==='DRAFT'&&item.moderation_status==='PENDING'&&item.moderation_comment==null : null);
}
function ItemStatus({item}) {
  if (item.reserved) return <span className="pill attention">В резерве</span>;
  if (item.availability_status==='ARCHIVED') return <Status value="ARCHIVED"/>;
  if (item.availability_status==='DRAFT') {
    if (item.moderation_status==='REJECTED') return <span className="pill warn">Нужна доработка</span>;
    const submitted=submittedForReview(item);
    if(submitted===null) return <span className="pill attention">Черновик / проверка</span>;
    return submitted ? <span className="pill attention">На модерации</span> : <Status value="DRAFT"/>;
  }
  if(item.availability_status==='AVAILABLE'&&item.publicly_available===false) return <span className="pill neutral">Недоступна для обмена</span>;
  return <Status value={item.availability_status}/>;
}
function ListingCard({item,mine,pending,onOpen}) {
  const Icon=categoryIcons[item.category_id]??Package;
  const [broken,setBroken]=useState(false);
  const hasPhoto=item.photo_id && !broken;
  useEffect(()=>setBroken(false),[item.photo_id]);
  const draft=item.availability_status==='DRAFT'&&submittedForReview(item)===false;
  const action=pending?'Проверить карточку':mine&&draft?(item.moderation_status==='REJECTED'?'Доработать карточку':'Продолжить черновик'):
    mine&&item.availability_status==='AVAILABLE'&&!item.reserved?'Управлять желаниями':'Открыть карточку';
  return <article className={'item-card'+(hasPhoto?' has-photo':'')}>
    <button className="item-link" data-catalog-item={item.id} type="button" onClick={onOpen}>
      <div className="item-image">
        {hasPhoto ? <img src={appPath('/api/photos/'+item.photo_id)} alt="" loading="lazy" onError={()=>setBroken(true)} onLoad={e=>{if(e.currentTarget.naturalWidth<=1||e.currentTarget.naturalHeight<=1) setBroken(true);}}/> :
          <span className="item-placeholder" aria-label="Без фотографии"><Icon size={26} strokeWidth={1.5} aria-hidden="true"/></span>}
        {hasPhoto&&item.demo_photo&&<small className="demo-photo-label">Демо-фото</small>}
      </div>
      <div className="item-text">
        <div className="item-category">{item.category}{!hasPhoto&&<span> · {item.photo_id?'Фото недоступно':'Без фото'}</span>}</div>
        <h2>{item.title}</h2>
        <div className="item-condition">{label(item.condition)??'Состояние не указано'}</div>
        <div className="item-meta">
          <span className="item-price">{money(item.exchange_value ?? item.declared_value)} <small>баллов</small></span>
          {(mine||pending)&&<ItemStatus item={item}/>}
        </div>
        <div className="item-bottom">
          <span>{action}</span>
          <ArrowUpRight size={17} aria-hidden="true"/>
        </div>
      </div>
    </button>
  </article>;
}

const PAGE_SIZE=50;
const initialFilters={query:'',categoryId:'',minValue:'',maxValue:'',condition:'',sort:'RELEVANCE'};
const sorts=[['RELEVANCE','По релевантности'],['PRICE_ASC','Сначала дешевле'],['PRICE_DESC','Сначала дороже'],['NEWEST','Сначала новые']];

// A flat native select preserves keyboard navigation while showing the category hierarchy.
function categoryOptions(categories) {
  const ids=new Set(categories.map(c=>c.id));
  const visited=new Set();
  const options=[];
  function visit(category,depth) {
    if (visited.has(category.id)) return;
    visited.add(category.id);
    options.push([category.id,'\u00a0\u00a0'.repeat(depth)+category.name]);
    categories.filter(c=>c.parent_category_id===category.id).forEach(c=>visit(c,depth+1));
  }
  categories.filter(c=>!ids.has(c.parent_category_id)).forEach(c=>visit(c,0));
  categories.forEach(c=>visit(c,0));
  return options;
}
function CategorySelect({categories,value,onChange,all='Выберите категорию',required=false,name,ariaLabel}) {
  return <select name={name} aria-label={ariaLabel} value={value} onChange={onChange} required={required}>
    <option value="">{all}</option>
    {categoryOptions(categories).map(([id,title])=><option key={id} value={id}>{title}</option>)}
  </select>;
}
function ConditionSelect({value,onChange,all='Любое состояние',required=false,name}) {
  return <select name={name} value={value} onChange={onChange} required={required}>
    <option value="">{all}</option>{conditions.map(v=><option key={v} value={v}>{label(v)}</option>)}
  </select>;
}
function activeParams(filters) {
  return Object.fromEntries(Object.entries(filters).filter(([,v])=>v!==''));
}
function FilterBar({draft,update,apply,clear,applied,categories}) {
  const set=name=>e=>update({...draft,[name]:e.target.value});
  const selected=[applied.query, categories.find(c=>String(c.id)===applied.categoryId)?.name,
    applied.minValue!=='' && `От ${money(applied.minValue)} баллов`,applied.maxValue!=='' && `До ${money(applied.maxValue)} баллов`,
    applied.condition && label(applied.condition),applied.sort!=='RELEVANCE' && sorts.find(([v])=>v===applied.sort)?.[1]].filter(Boolean);
  const unapplied=Object.keys(draft).some(k=>draft[k]!==applied[k]);
  return <form className="catalog-toolbar catalog-filters" onSubmit={apply}>
    <label className="search-field">Поиск по названию и описанию<span className="search-input"><Search size={20} aria-hidden="true"/>
      <input maxLength={150} value={draft.query} onChange={set('query')} placeholder="Например, настольная лампа"/></span></label>
    <label>Категория<CategorySelect categories={categories} value={draft.categoryId} all="Все категории" onChange={set('categoryId')}/></label>
    <label>Состояние<ConditionSelect value={draft.condition} onChange={set('condition')}/></label>
    <div className="catalog-value-range">
      <label>Оценка от<input type="number" min="0" max="9999999999.99" step="0.01" value={draft.minValue} onChange={set('minValue')} placeholder="0"/></label>
      <label>Оценка до<input type="number" min={draft.minValue||0} max="9999999999.99" step="0.01" value={draft.maxValue} onChange={set('maxValue')}/></label>
    </div>
    <label className="catalog-sort">Сортировка<select value={draft.sort} onChange={set('sort')}>
      {sorts.map(([v,t])=><option key={v} value={v}>{t}</option>)}
    </select></label>
    <div className="filter-actions"><button type="submit">Найти вещи</button>
      {(selected.length>0 || Object.keys(draft).some(k=>draft[k]!==initialFilters[k])) &&
        <button type="button" className="secondary" onClick={clear}>Сбросить</button>}</div>
    {(selected.length>0||unapplied) && <div className="selected-filters" aria-label="Применённые фильтры">
      {selected.map((v,i)=><span className="pill neutral" key={i}>{v}</span>)}
      {unapplied&&<span className="muted unapplied-filters">Изменения вступят в силу после поиска.</span>}
    </div>}
  </form>;
}

// These drafts live only in the open application tab. Files stay as File objects until publication.
const catalogSessions=new Map();
let nextTargetRequest=0;
const emptyPublication=()=>({title:'',categoryId:'',description:'',condition:'',declaredValue:'',wishes:[],files:[],open:true,editing:null,sending:false,error:''});
function hasPublicationInput(publication) {
  return Boolean(publication.title||publication.categoryId||publication.description||publication.condition||publication.declaredValue!==''||
    publication.wishes.length||publication.files.length||publication.editing!==null||!publication.open);
}
function useCatalogSession(actor,mode) {
  const key=`${actor.id}:${mode}`;
  if(!catalogSessions.has(key)) {
    let state={query:initialFilters,draft:initialFilters,page:0,creating:false,publication:emptyPublication(),handledTargetRequests:[]};
    const listeners=new Set();
    catalogSessions.set(key,{snapshot:()=>state,subscribe:listener=>{
      listeners.add(listener);
      return ()=>listeners.delete(listener);
    },update:patch=>{
      state={...state,...(typeof patch==='function'?patch(state):patch)};
      [...listeners].forEach(listener=>listener());
    }});
  }
  const session=catalogSessions.get(key);
  return [useSyncExternalStore(session.subscribe,session.snapshot),session.update];
}

export function Catalog({mode,env,context,focus:routeFocus}) {
  const mine=mode==='mine', pending=mode==='moderation';
  const [session,updateSession]=useCatalogSession(env.actor,mode);
  const {query,draft,page,creating,publication}=session;
  const [previewId,setPreviewId]=useState(null);
  const [retry,setRetry]=useState(0);
  const [targetPrefillBlocked,setTargetPrefillBlocked]=useState(false);
  const handledContext=useRef(null);
  const createToggle=useRef(null);
  const listOrigin=useRef(null);
  const mounted=useRef(true);
  useEffect(()=>{
    mounted.current=true;
    return ()=>{mounted.current=false;};
  },[]);
  useEffect(()=>{
    if(!mine||!context?.add||handledContext.current===context) return;
    handledContext.current=context;
    const target=context.targetWish;
    if(context.targetRequest&&session.handledTargetRequests.includes(context.targetRequest)) {
      setTargetPrefillBlocked(false);return;
    }
    const alreadyAdded=target&&publication.wishes.some(w=>w.target?.id===target.id);
    const blocked=Boolean(target&&!alreadyAdded&&(publication.sending||publication.wishes.length>=5||publication.editing!==null));
    setTargetPrefillBlocked(blocked);
    updateSession(previous=>({
      creating:true,
      handledTargetRequests:context.targetRequest?[...previous.handledTargetRequests,context.targetRequest]:previous.handledTargetRequests,
      ...(target&&!alreadyAdded&&!blocked?{publication:{...previous.publication,wishes:[...previous.publication.wishes,
        {categoryId:target.category_id,target,desiredCondition:''}]}}:{})
    }));
  },[mine,context]);
  const params=new URLSearchParams({mine,pending,offset:page*PAGE_SIZE,...activeParams(query)});
  const list=useData('/api/items/search?'+params,env.revision+retry);
  useEffect(()=>{
    if(list.data&&page>0&&list.data.offset>=list.data.total) updateSession({page:Math.max(0,Math.ceil(list.data.total/list.data.limit)-1)});
  },[list.data,page]);
  function apply(event) {
    event.preventDefault();
    const applied={...draft,query:draft.query.trim()};
    updateSession({query:applied,draft:applied,page:0});
    setRetry(previous=>previous+1);
  }
  function clear() {
    updateSession({draft:initialFilters,query:initialFilters,page:0});
  }
  function openFocus(id) {
    listOrigin.current={id,y:window.scrollY};
    env.go(mode,id,null,{catalogOrigin:true});
  }
  useEffect(()=>{
    if(routeFocus||!listOrigin.current) return;
    const origin=listOrigin.current;
    listOrigin.current=null;
    const frame=requestAnimationFrame(()=>{
      document.querySelector(`[data-catalog-item="${origin.id}"]`)?.focus({preventScroll:true});
      window.scrollTo({top:origin.y});
    });
    return ()=>cancelAnimationFrame(frame);
  },[routeFocus]);
  function closeFocus() {
    const back=context?.returnTo;
    if(context?.catalogOrigin) window.history.back();
    else if(back) env.go(back.page,back.focus??null,null,back.section?{section:back.section}:undefined);
    else env.go(mode);
  }
  function updatePublication(patch) {
    updateSession(previous=>({publication:{...previous.publication,...(typeof patch==='function'?patch(previous.publication):patch)}}));
  }
  function publicationComplete(id) {
    updateSession({creating:false,publication:emptyPublication()});
    if(mounted.current&&window.location.hash.split('/')[0]===`#${mode}`) {
      setPreviewId(null);
      env.go(mode,id,'Карточка отправлена на модерацию.',{returnTo:{page:mode}});
    } else env.changed('Карточка отправлена на модерацию.');
  }
  function showCreation() {
    updateSession({creating:true});
    createToggle.current?.focus();
    createToggle.current?.scrollIntoView({block:'start'});
  }
  const noFilters=Object.keys(query).every(k=>query[k]===initialFilters[k]);
  const hasInput=hasPublicationInput(publication);
  return <>
    {mine && <section className="create-section">
      <button ref={createToggle} className="create-toggle" type="button" aria-expanded={creating} aria-controls="create-publication" onClick={()=>updateSession({creating:!creating})}>
        <span className="create-icon"><Plus size={24} aria-hidden="true"/></span><span><strong>{!creating&&hasInput?'Продолжить объявление':'Добавить вещь'}</strong>
        <small>{creating?'Заполните карточку и отправьте её на проверку':hasInput?'Ввод сохранён до обновления страницы':'Создайте карточку для обмена'}</small></span><span className="create-arrow">{creating?<ChevronUp size={20}/>:<ChevronDown size={20}/>}</span>
      </button>
      <div id="create-publication" className="create-form" hidden={!creating}>{targetPrefillBlocked&&context?.targetWish&&!publication.wishes.some(w=>w.target?.id===context.targetWish.id)&&
          <p className="notice">Продолжите заполнение объявления. Чтобы получить «{context.targetWish.title}», добавьте её в желания.</p>}
        <CreatePublication env={env} openItem={setPreviewId}
        publication={publication} update={updatePublication} after={publicationComplete}/></div>
    </section>}
    <FilterBar draft={draft} update={draft=>updateSession({draft})} applied={query} apply={apply} clear={clear} categories={env.categories}/>
    <Result state={list}>{({items:rows,total,limit,offset})=> <>
      <div className="catalog-results"><h2>{mine?'Ваши карточки':pending?'На модерации':'Доступные вещи'}</h2><span className="catalog-count" role="status">{total===0?'Нет результатов':rows.length?`${offset+1}–${Math.min(offset+rows.length,total)} из ${total}`:`Найдено ${total}`}</span></div>
      {!rows.length ? <div className="empty-state"><Package size={32} strokeWidth={1.5}/><h3>{total>0?'Страница больше недоступна':noFilters?(mine?'У вас пока нет вещей':pending?'Все карточки проверены':'Пока нет доступных вещей'):'Вещи по этому запросу не найдены'}</h3>
        <p>{total>0?'Возвращаемся к доступным результатам.':noFilters?(mine?'Добавьте вещь, которую готовы отдать.':pending?'Новые объявления появятся после отправки участниками.':'Опубликованные вещи появятся в каталоге.'):'Измените запрос или уберите часть фильтров.'}</p>
        {total===0&&(mine&&noFilters?<button type="button" onClick={showCreation}>{hasInput?'Продолжить объявление':'Добавить вещь'}</button>:!noFilters&&<button type="button" className="secondary" onClick={clear}>Сбросить фильтры</button>)}
      </div> : <div className={"card-grid"+(rows.some(item=>item.photo_id)?" with-photos":"")}>{rows.map(item=><ListingCard item={item} key={item.id} mine={mine} pending={pending} onOpen={()=>openFocus(item.id)}/>)}</div>}
      <Pager page={page} onChange={n=>{updateSession({page:n});window.scrollTo({top:0,behavior:'auto'});}} hasNext={offset+limit<total}/>
    </>}</Result>
    {routeFocus && <Item key={routeFocus} id={routeFocus} env={env} close={closeFocus} pending={pending}/>}
    {previewId&&<Item key={previewId} id={previewId} env={env} close={()=>setPreviewId(null)} preview/>}
  </>;
}

function CreatePublication({env,openItem,publication,update,after}) {
  const {wishes,editing,files,open,sending:busy,error}=publication;
  const [previews,setPreviews]=useState([]);
  const [photoError,setPhotoError]=useState('');
  const [discarding,setDiscarding]=useState(false);
  const formRef=useRef(null);
  useEffect(()=>{
    const urls=files.map(file=>URL.createObjectURL(file));
    setPreviews(urls);
    return ()=>urls.forEach(url=>URL.revokeObjectURL(url));
  },[files]);
  function changeFiles(event) {
    const additions=Array.from(event.currentTarget.files);
    event.currentTarget.value='';
    const combined=[...files];
    for (const file of additions) {
      if(!combined.some(f=>f.name===file.name&&f.size===file.size&&f.lastModified===file.lastModified)) combined.push(file);
    }
    if(combined.reduce((sum,file)=>sum+file.size,0)>8*1024*1024) {
      setPhotoError('Выберите фотографии общим размером до 8 МБ');return;
    }
    update({files:combined});setPhotoError('');
  }
  function fieldValue(name) {
    return {value:publication[name],onChange:e=>update({[name]:e.target.value})};
  }
  function startWish(index) {
    update({editing:{index,draft:initialWishDraft(wishes[index])}});
  }
  async function submit(event) {
    event.preventDefault();
    if (editing!==null || busy || discarding) return;
    update({error:''});setPhotoError('');
    if (!files.length) {setPhotoError('Добавьте хотя бы одну фотографию');formRef.current?.querySelector('input[type=file]')?.focus();return;}
    if (files.some(file=>file.size>8*1024*1024)||files.reduce((sum,file)=>sum+file.size,0)>8*1024*1024) {
      setPhotoError('Выберите фотографии общим размером до 8 МБ');return;
    }
    const card={title:publication.title,categoryId:Number(publication.categoryId),description:publication.description,
      condition:publication.condition,declaredValue:Number(publication.declaredValue),wishes:wishes.map(wishBody),openToOffers:open};
    const form=new FormData();
    form.append('card',new Blob([JSON.stringify(card)],{type:'application/json'}));
    files.forEach(file=>form.append('files',file));
    update({sending:true});
    try {const result=await post('/api/items/publish',form);after(result.id);}
    catch(e){update({error:e.message,sending:false});}
  }
  return <div className="publication">
    <h3>О вещи</h3>
    <form ref={formRef} id="publication-card" className="form" onSubmit={submit}>
      <fieldset disabled={busy} className="publication-fields">
      <div className="fields">
        <label>Название<input name="title" required maxLength={200} {...fieldValue('title')}/></label>
        <label>Категория<CategorySelect name="categoryId" categories={env.categories} required {...fieldValue('categoryId')}/></label>
        <label>Описание<textarea name="description" required maxLength={4000} rows={3} {...fieldValue('description')}/></label>
        <label>Состояние<ConditionSelect name="condition" required all="Выберите состояние" {...fieldValue('condition')}/></label>
        <label>Оценка в баллах<input type="number" name="declaredValue" required min="0" max="9999999999.99" step="0.01" {...fieldValue('declaredValue')}/></label>
      </div>
      <div className="publication-photos">
        <label>Фотографии (хотя бы одна)<input type="file" name="file" accept="image/png,image/jpeg,image/webp" multiple onChange={changeFiles}/></label>
        <p className="muted">PNG, JPEG или WebP. До 8 МБ суммарно. Можно добавлять несколько раз.</p>
        {photoError&&<p className="alert" role="alert">{photoError}</p>}
        {!!files.length && <ul className="publication-previews" aria-label="Выбранные фотографии">{files.map((file,i)=><li key={`${file.name}-${file.lastModified}-${file.size}`}>
          {previews[i]&&<img src={previews[i]} alt={file.name}/>}
          <button type="button" className="secondary icon-button" aria-label={`Удалить фото ${file.name}`} onClick={()=>update({files:files.filter((_,idx)=>idx!==i)})}><X size={15}/></button>
          <small>{file.name}</small>
        </li>)}</ul>}
      </div>
      </fieldset>
    </form>
    <section className="publication-wishes">
      <h3>Что хотите получить <small className="muted">(необязательно)</small></h3>
      <p className="muted">Укажите до пяти вещей или категорий. По ним система будет искать подходящий обмен.</p>
      <WishRows wishes={wishes} env={env} openItem={openItem} edit={editing===null&&!busy?startWish:null}
        remove={editing===null&&!busy?i=>update({wishes:wishes.filter((_,idx)=>idx!==i)}):null}/>
      {editing!==null ? <WishEditor key={editing.index} env={env} openItem={openItem} draft={editing.draft}
        changeDraft={draft=>update({editing:{...editing,draft}})} onCancel={()=>update({editing:null})}
        onSave={wish=>update({wishes:editing.index===wishes.length?[...wishes,wish]:wishes.map((w,i)=>i===editing.index?wish:w),editing:null})}/> :
        wishes.length<5 && <button className="secondary" type="button" disabled={busy} onClick={()=>startWish(wishes.length)}>Добавить желание</button>}
      <label className="check offer-setting"><input type="checkbox" checked={open} disabled={busy} onChange={e=>update({open:e.target.checked})}/>
        Рассматривать другие предложения, если нет явных желаний</label>
    </section>
    {error && <p className="alert" role="alert">{error}</p>}
    <div className="publication-submit">
      {editing!==null&&<p className="muted">Сохраните или отмените текущее желание, чтобы отправить карточку.</p>}
      <p className="muted">После проверки карточка появится в каталоге, и начнётся подбор обмена.</p>
      <div className="row">
        <button type="submit" form="publication-card" disabled={busy||editing!==null||discarding}>{busy?'Отправка…':'Отправить на модерацию'}</button>
        {!busy&&!discarding&&hasPublicationInput(publication)&&<button type="button" className="secondary" onClick={()=>setDiscarding(true)}>Очистить форму</button>}
      </div>
      {discarding&&<div className="publication-discard"><p>Удалить незавершённое объявление?</p><div className="row">
        <button type="button" className="secondary" onClick={()=>{update(emptyPublication());setPhotoError('');setDiscarding(false);}}>Очистить</button>
        <button type="button" onClick={()=>setDiscarding(false)}>Продолжить заполнение</button>
      </div></div>}
    </div>
  </div>;
}

const wishBody=wish=>({categoryId:Number(wish.categoryId),targetItemId:wish.target?.id??null,desiredCondition:wish.desiredCondition||null});
function replacementWishBody(wish,previous) {
  return {...wishBody(wish),minValue:previous.min_value,maxValue:previous.max_value,
    city:previous.city,acceptsPoints:previous.accepts_points};
}
function wishFromRow(row) {
  return {categoryId:row.category_id,desiredCondition:row.desired_condition,target:row.target_item_id ? {
    id:row.target_item_id,title:row.target_title,photo_id:row.target_photo_id,category_id:row.category_id,visible:row.target_visible
  } : null};
}
function ItemThumbnail({item}) {
  const [broken,setBroken]=useState(false);
  useEffect(()=>setBroken(false),[item.photo_id]);
  return <span className="wish-thumbnail">{item.photo_id&&!broken?<img loading="lazy" src={appPath('/api/photos/'+item.photo_id)} alt="" onError={()=>setBroken(true)} onLoad={e=>{if(e.currentTarget.naturalWidth<=1||e.currentTarget.naturalHeight<=1) setBroken(true);}}/>:
    <Package size={22} strokeWidth={1.5} aria-hidden="true"/>}</span>;
}
function WishRows({wishes,env,openItem,edit,remove}) {
  if (!wishes.length) return null;
  return <ul className="wish-rows">{wishes.map((wish,i)=>{
    const target=wish.target;
    return <li key={wish.id??i} className="wish-row">
      {target&&<ItemThumbnail key={target.id} item={target}/>}
      <div className="wish-summary"><strong>{target?(target.title??'Конкретная вещь недоступна'):
        env.categories.find(c=>c.id===Number(wish.categoryId))?.name??'Категория недоступна'}</strong>
        <small>{wish.desiredCondition?`Предпочтение: ${label(wish.desiredCondition)}`:'Любое состояние'}</small>
        {target&&target.visible!==false&&target.title&&<button type="button" className="text-button" onClick={()=>openItem(target.id)}>Открыть карточку</button>}
      </div>
      <div className="wish-actions">{edit&&<button type="button" className="secondary" onClick={()=>edit(i)}>Заменить</button>}
        {remove&&<button type="button" className="secondary" onClick={()=>remove(i)}>Удалить</button>}</div>
    </li>;
  })}</ul>;
}
function TargetPicker({env,selected,selectTarget,openItem}) {
  const [draft,setDraft]=useState('');
  const [query,setQuery]=useState('');
  const [retry,setRetry]=useState(0);
  const [page,setPage]=useState(0);
  const [category,setCategory]=useState('');
  const params=new URLSearchParams({excludeMine:true,query,offset:page*PAGE_SIZE,...(category?{categoryId:category}:{})});
  const state=useData('/api/items/search?'+params,env.revision+retry);
  function search(){setQuery(draft.trim());setPage(0);setRetry(previous=>previous+1);}
  return <div className="target-picker">
    <div className="target-picker-filters">
      <label>Поиск вещи<input maxLength={150} value={draft} placeholder="Название или описание" onChange={e=>setDraft(e.target.value)}
        onKeyDown={e=>{if(e.key==='Enter'){e.preventDefault();search();}}}/></label>
      <label>Категория поиска<CategorySelect categories={env.categories} value={category} all="Все категории" onChange={e=>{setCategory(e.target.value);setQuery(draft.trim());setPage(0);}}/></label>
      <button type="button" className="secondary" onClick={search}>Найти</button>
    </div>
    <Result state={state}>{({items,total,offset,limit})=><>
      <p className="muted" role="status">Доступно {total} вещей</p>
      <ul className="wish-rows target-results">{items.map(item=><li className="wish-row" key={item.id}>
        <ItemThumbnail item={item}/><div className="wish-summary"><button type="button" className="text-button" onClick={()=>openItem(item.id)}>{item.title}</button>
          <small>{label(item.condition)} · {money(item.exchange_value)} баллов</small></div>
        <button type="button" className="secondary" disabled={selected?.id===item.id} onClick={()=>selectTarget({...item,visible:true})}>
          {selected?.id===item.id?'Выбрано':'Выбрать'}</button>
      </li>)}</ul>
      {!items.length&&<p className="muted">Попробуйте изменить запрос.</p>}
      <Pager page={page} onChange={setPage} hasNext={offset+limit<total}/>
    </>}</Result>
  </div>;
}
function initialWishDraft(initial,fixedTarget) {
  return {type:initial?.target||fixedTarget?'item':'category',category:initial?.categoryId??'',
    target:fixedTarget??initial?.target??null,condition:initial?.desiredCondition??''};
}
function WishEditor({initial,env,onSave,onCancel,openItem,fixedTarget,draft,changeDraft,replacing=false,preservingFilters=false,existingWishes=[]}) {
  const [local,setLocal]=useState(()=>initialWishDraft(initial,fixedTarget));
  const current=draft??local;
  const {type,category,target,condition}=current;
  const sameWish=type==='item'&&target&&existingWishes.some(w=>w.target_item_id===target.id&&w.category_id===target.category_id&&
    (w.desired_condition??'')===condition&&w.min_value==null&&w.max_value==null&&w.city==null&&!w.accepts_points);
  function change(name,value) {
    const next={...current,[name]:value};
    if(changeDraft) changeDraft(next);
    else setLocal(next);
  }
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  async function save(){
    setBusy(true);setError('');
    try{await onSave({categoryId:type==='item'?target.category_id:category,target:type==='item'?target:null,desiredCondition:condition});}
    catch(e){setError(e.message);}
    finally{setBusy(false);}
  }
  return <div className="wish-editor">
    {!fixedTarget&&<div className="wish-kind" role="group" aria-label="Тип желания">
      <button className={type==='category'?'':'secondary'} type="button" aria-pressed={type==='category'} onClick={()=>change('type','category')}>Категория</button>
      <button className={type==='item'?'':'secondary'} type="button" aria-pressed={type==='item'} onClick={()=>change('type','item')}>Конкретная вещь</button>
    </div>}
    {type==='category'?<label>Желаемая категория<CategorySelect categories={env.categories} value={category} onChange={e=>change('category',e.target.value)}/></label>:
      <>{target&&<div className="wish-row selected-target"><ItemThumbnail key={target.id} item={target}/>
        <div className="wish-summary"><strong>{target.title??'Вещь недоступна'}</strong>{!fixedTarget&&target.visible!==false&&target.title&&
          <button type="button" className="text-button" onClick={()=>openItem(target.id)}>Открыть карточку</button>}</div>
        {!fixedTarget&&<button type="button" className="secondary" onClick={()=>change('target',null)}>Изменить выбор</button>}
      </div>}{!fixedTarget&&(!target||target.visible===false)&&<TargetPicker env={env} selected={target} selectTarget={target=>change('target',target)} openItem={openItem}/>}</>}
    <label>Желаемое состояние<ConditionSelect value={condition} onChange={e=>change('condition',e.target.value)}/></label>
    <p className="muted">Вещи в другом состоянии также могут подойти для обмена.</p>
    {replacing?<p className="muted">При сохранении желание получит новую дату, даже если его параметры остались прежними.
      {preservingFilters&&' Ранее заданные дополнительные условия сохранятся.'}</p>:
      sameWish?<p className="muted">Такое желание уже есть. Чтобы повторить интерес после отказа или истечения срока, нажмите «Отмена», затем «Заменить» у этого желания и сохраните его.</p>:
      fixedTarget&&<p className="muted">Если желание уже есть, повторить интерес после отказа или истечения срока можно в карточке своей вещи через «Заменить» и сохранение желания.</p>}
    {error&&<p className="alert" role="alert">{error}</p>}
    <div className="row"><button type="button" disabled={busy||(type==='item'?(!target||target.visible===false):!category)} onClick={save}>
      {busy?'Сохранение…':'Сохранить желание'}</button>
      {onCancel&&<button type="button" className="secondary" disabled={busy} onClick={onCancel}>Отмена</button>}</div>
  </div>;
}

function Item({id,env:outerEnv,close,pending,preview=false}) {
  const [dialogNotice,setDialogNotice]=useState('');
  const env={...outerEnv,changed:message=>{
    setDialogNotice(message??'');
    outerEnv.changed(message);
  }};
  const details=useData('/api/items/'+id,env.revision);
  const [search,setSearch]=useState(null);
  const [previewId,setPreviewId]=useState(null);
  const dialog=useRef(null);
  useEffect(()=>{
    const node=dialog.current;
    node.showModal();
    return ()=>{if(node.open) node.close();};
  },[]);
  return <>
    <dialog ref={dialog} className="item-dialog" aria-label="Карточка вещи" onCancel={event=>{event.preventDefault();close();}}>
      <div className="dialog-toolbar"><span>Карточка вещи</span><button type="button" className="secondary icon-button" aria-label="Закрыть карточку" onClick={close}><X size={21}/></button></div>
      <div className="dialog-content">{dialogNotice && <p className="notice" role="status">{dialogNotice}</p>}<Result state={details}>{({item,photos,wishes,openToOffers})=>{
        const owner=item.owner_id===env.actor.id;
        const participant=env.has('PARTICIPANT');
        const ownerParticipant=owner&&participant;
        const draft=item.availability_status==='DRAFT';
        const open=item.availability_status==='AVAILABLE';
        const publiclyAvailable=item.publicly_available===true;
        const underReview=submittedForReview(item)===true;
        const target={...item,photo_id:photos[0]?.id,visible:true};
        return <>
          <h2 className="dialog-title">{item.title}</h2>
          <p className="meta">{label(item.condition)} · <strong>{money(item.exchange_value ?? item.declared_value)} баллов</strong> · <ItemStatus item={item}/></p>
          <Photos files={photos}/>
          <p className="item-description">{item.description}</p>
          {item.moderation_comment&&item.moderation_comment!=='Черновик'&&<p className={item.moderation_status==='REJECTED'?'alert':'notice'}>Комментарий модератора. {item.moderation_comment}</p>}
          {item.reserved && <p className="notice">Вещь зарезервирована в действующем обмене.</p>}
          {open&&!item.reserved&&!publiclyAvailable&&<p className="notice">Вещь сейчас не участвует в подборе обменов.</p>}
          {ownerParticipant&&!preview&&underReview&&<p className="notice">Карточка отправлена на модерацию. После одобрения она появится в каталоге, и начнётся подбор обмена.</p>}
          {ownerParticipant&&!preview&&draft&&!underReview&&<p className="muted">{item.moderation_status==='REJECTED'?'Исправьте карточку и отправьте её повторно.':'Добавьте хотя бы одну фотографию и отправьте карточку на проверку.'}</p>}
          {ownerParticipant && !preview && draft && !underReview && <div className="catalog-dialog-action"><Disclosure title="Фотографии и отправка на модерацию">
            <Upload path={`/api/items/${id}/photos`} after={()=>env.changed('Фотография добавлена')}/>
            <Form fields={cardFields([]).filter(f=>f.name!=='categoryId').map(f=>({...f,value:item[{declaredValue:'declared_value'}[f.name]??f.name]}))}
              button="Отправить на модерацию" submit={b=>post(`/api/items/${id}/submit`,b)} after={()=>env.changed('Карточка отправлена')}/>
          </Disclosure></div>}
          {env.has('ADMIN') && pending && !preview && underReview && <Disclosure title="Решение модерации">
            <Form fields={[select('approved','Одобрить карточку',yesNo,{...required,as:'boolean'}),
              number('value','Итоговая оценка',{step:0.01,value:item.declared_value}),note('note','Комментарий к решению')]}
              button="Сохранить решение" submit={b=>post(`/api/items/${id}/moderation`,b)}
              after={()=>{close();env.changed('Решение модерации сохранено');}}/>
          </Disclosure>}
          {ownerParticipant && !preview && (open||draft) && <WishManager id={id} env={env} wishes={wishes} openToOffers={openToOffers}
            reserved={item.reserved} publiclyAvailable={publiclyAvailable} stale={Boolean(details.refreshing||details.error)} openItem={setPreviewId}/>}
          {!owner&&!preview&&publiclyAvailable&&participant&&<div className="catalog-dialog-action"><TargetWish item={target} env={env} openItem={setPreviewId}/></div>}
          {publiclyAvailable&&!preview&&env.has('ADMIN')&&<Disclosure title="Подбор кругового обмена">
            <p className="muted">Проверка показывает возможные замкнутые варианты, в том числе со свободным выбором. Предложить обмен можно, если на каждом звене есть подходящее явное желание. После резерва все участники подтверждают участие.</p>
            <Action run={()=>request(`/api/exchanges/cycles/${id}`)} after={setSearch}>Проверить возможные циклы</Action>
            {search && (search.length ? <>
              <p className="muted">{search.length===100?'Показаны первые 100 подходящих циклов.':`Найдено циклов: ${search.length}`}</p>
              <ul className="cycle-list">{search.map((row,i)=><li key={i}>{(row.itemTitles??[]).join(' → ')} ↻</li>)}</ul>
            </> : <p>Пока подходящего замкнутого обмена нет.</p>)}
            <Action run={()=>post(`/api/exchanges/proposals/${id}`,{})}
              after={r=>r.chainId ? env.go('exchanges',r.chainId,'Предложение отправлено участникам') : env.changed('Пока нет доступного цикла с явными желаниями на каждом звене')}>Предложить обмен</Action>
          </Disclosure>}
        </>;
      }}</Result></div>
    </dialog>
    {previewId&&<Item key={previewId} id={previewId} env={env} close={()=>setPreviewId(null)} preview/>}
  </>;
}
// Only fetch the first distinct receiving items, regardless of how many cycles contain them.
const OFFER_OPTION_LIMIT=10;
async function loadOfferOptions(id,ownerId) {
  const cycles=await request(`/api/exchanges/cycles/${id}`);
  const ids=[...new Set(cycles.filter(c=>String(c.itemIds[0])===String(id)&&c.itemIds.length>1).map(c=>c.itemIds[1]))];
  const items=await Promise.all(ids.slice(0,OFFER_OPTION_LIMIT).map(async targetId=>{
    try {
      const {item,photos}=await request(`/api/items/${targetId}`);
      if(item.owner_id===ownerId||!item.publicly_available||item.reserved) return null;
      return {...item,photo_id:photos[0]?.id,visible:true};
    } catch(e) {
      if(e.status===403||e.status===404) return null;
      throw e;
    }
  }));
  return {items:items.filter(Boolean),limited:ids.length>OFFER_OPTION_LIMIT||cycles.length===100};
}
function OfferChoices({id,env,busy,disabled,saveChoices,openItem}) {
  const [state,setState]=useState({loading:true,data:null});
  const [attempt,setAttempt]=useState(0);
  const [selected,setSelected]=useState([]);
  const [error,setError]=useState('');
  const [saved,setSaved]=useState(false);
  const saving=useRef(false);
  const loadKey=`${id}:${env.revision}:${attempt}`;
  useEffect(()=>{
    let active=true;
    setState({loading:true,data:null});setSelected([]);setSaved(false);
    loadOfferOptions(id,env.actor.id).then(data=>{
      if(active) setState({loadKey,data});
    },e=>{
      if(active) setState({loadKey,error:e.message,data:null});
    });
    return ()=>{active=false;};
  },[loadKey,env.actor.id]);
  const ready=state.loadKey===loadKey&&!state.loading&&!state.error;
  const blocked=busy||disabled||saved||!ready;
  function toggle(targetId,checked) {
    setSelected(previous=>checked?[...previous,targetId]:previous.filter(value=>value!==targetId));
  }
  async function save() {
    if(blocked||saving.current||!selected.length||selected.length>5) return;
    saving.current=true;setError('');
    try {
      await saveChoices(state.data.items.filter(item=>selected.includes(item.id)));
      setSaved(true);
    } catch(e) {setError(e.message);}
    finally {saving.current=false;}
  }
  return <section className="wish-manager catalog-dialog-action">
    <h3>Возможные встречные вещи</h3>
    <p className="muted">Выберите, что хотите получить за свою вещь. Варианты могут измениться. Если обмен будет найден, каждый участник отдельно подтвердит участие.</p>
    <Result state={{...(state.loadKey===loadKey?state:{loading:true}),retry:()=>setAttempt(previous=>previous+1)}}>{({items,limited})=><>
      {items.length>0?<><ul className="wish-rows target-results">{items.map(item=><li key={item.id} className="wish-row">
        <ItemThumbnail item={item}/><div className="wish-summary"><strong>{item.title}</strong>
          <small>{label(item.condition)} · {money(item.exchange_value)} баллов</small>
          <button type="button" className="text-button" onClick={()=>openItem(item.id)}>Открыть карточку</button></div>
        <div className="wish-actions"><label className="check"><input type="checkbox" aria-label={`Выбрать «${item.title}»`} checked={selected.includes(item.id)}
          disabled={blocked||selected.length>=5&&!selected.includes(item.id)} onChange={e=>toggle(item.id,e.target.checked)}/>Выбрать</label></div>
      </li>)}</ul>
        <p className="muted" role="status">Выбрано {selected.length} из 5 желаний</p>
      </>:<p className="muted">Пока нет доступных встречных вещей.</p>}
      {limited&&<p className="muted">Показана часть подходящих вариантов.</p>}
      <div className="row">
        {items.length>0&&<button type="button" disabled={blocked||!selected.length} onClick={save}>
          {busy?'Сохранение…':selected.length>1?'Добавить выбранные желания':'Добавить выбранное желание'}</button>}
        <button type="button" className="secondary" disabled={busy||disabled||saved} onClick={()=>{setError('');setAttempt(previous=>previous+1);}}>Обновить варианты</button>
      </div>
    </>}</Result>
    {error&&<p className="alert" role="alert">{error}</p>}
  </section>;
}
function WishManager({id,env,wishes,openToOffers,reserved,publiclyAvailable,stale,openItem}) {
  const active=wishes.filter(w=>w.status==='ACTIVE');
  const [editing,setEditing]=useState(null);
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  async function changeOpen(enabled) {
    setBusy(true);setError('');
    try{await request(`/api/items/${id}/open-to-offers`,'PUT',{enabled});env.changed(enabled?'Свободный выбор разрешён':'Свободный выбор отключён');}
    catch(e){setError(e.message);}
    finally{setBusy(false);}
  }
  async function remove(wish) {
    setBusy(true);setError('');
    try{await request(`/api/items/${id}/wishes/${wish.id}`,'DELETE');setEditing(null);env.changed('Желание отменено');}
    catch(e){setError(e.message);}
    finally{setBusy(false);}
  }
  async function saveChoices(targets) {
    setBusy(true);setError('');
    try {
      await post(`/api/items/${id}/wishes/selection`,{
        wishes:targets.map(target=>({categoryId:target.category_id,targetItemId:target.id}))
      });
      env.changed(targets.length===1?'Желание сохранено':`Сохранено желаний: ${targets.length}`);
    } finally {setBusy(false);}
  }
  return <>
    {publiclyAvailable&&!reserved&&openToOffers&&!active.length&&<OfferChoices id={id} env={env} busy={busy}
      disabled={stale||Boolean(editing)} saveChoices={saveChoices} openItem={openItem}/>}
    <div className="catalog-dialog-action"><Disclosure title="Желания для этой вещи"><div className="wish-manager">
    {!active.length&&<p className="muted">{openToOffers?'Пока нет желаний. Для свободного выбора система покажет подходящие встречные вещи.':'Пока нет желаний. Добавьте желание или разрешите другие предложения.'}</p>}
    {reserved&&<p className="muted">Желания можно изменить после освобождения вещи из обмена.</p>}
    <WishRows env={env} wishes={active.map(w=>({...wishFromRow(w),id:w.id}))} openItem={openItem}
      edit={!reserved&&!busy&&!editing ? i=>setEditing(active[i]) : null} remove={!reserved&&!busy&&!editing ? i=>remove(active[i]) : null}/>
    {!reserved&&!editing&&active.some(w=>w.target_item_id)&&<p className="muted">После отказа или истечения срока можно повторно выразить интерес. Нажмите «Заменить» и сохраните желание.</p>}
    {!reserved&&(editing ? <WishEditor key={editing.id??'new'} initial={editing.id?wishFromRow(editing):null} env={env} openItem={openItem}
      replacing={Boolean(editing.id)} preservingFilters={editing.min_value!=null||editing.max_value!=null||editing.city!=null||editing.accepts_points===true}
      existingWishes={active} onCancel={()=>setEditing(null)} onSave={async wish=>{
        const path=`/api/items/${id}/wishes`;
        if(editing.id) await request(`${path}/${editing.id}`,'PUT',replacementWishBody(wish,editing));
        else await post(path,wishBody(wish));
        setEditing(null);env.changed(editing.id?'Желание заменено':'Желание сохранено');
      }}/> : active.length<5&&<button className="secondary" type="button" disabled={busy} onClick={()=>setEditing({})}>Добавить желание</button>)}
    <label className="check offer-setting"><input type="checkbox" checked={Boolean(openToOffers)} disabled={reserved||busy||Boolean(editing)}
      onChange={e=>changeOpen(e.target.checked)}/>Рассматривать другие предложения, если нет явных желаний</label>
    {error&&<p className="alert" role="alert">{error}</p>}
    {wishes.some(w=>w.status!=='ACTIVE')&&<details className="past-wishes"><summary>Прошлые желания</summary><ul>
      {wishes.filter(w=>w.status!=='ACTIVE').map(w=><li key={w.id}>
        {w.target_item_id?(w.target_title??'Конкретная вещь недоступна'):(env.categories.find(c=>c.id===w.category_id)?.name??'Категория недоступна')}
        {' '}<Status value={w.status}/></li>)}
    </ul></details>}
    </div></Disclosure></div>
  </>;
}
function TargetWish({item,env,openItem}) {
  const [mine,setMine]=useState('');
  const [page,setPage]=useState(0);
  const offers=useData('/api/items/search?mine=true&offset='+(page*PAGE_SIZE),env.revision);
  function createForTarget() {
    const targetWish={id:item.id,category_id:item.category_id,title:item.title,photo_id:item.photo_id,visible:true};
    env.go('mine',null,null,{add:true,targetWish,targetRequest:`${Date.now()}-${++nextTargetRequest}`});
  }
  return <Disclosure title="Хочу именно эту вещь">
    <Result state={offers}>{({items:rows,offset,limit,total})=>{
      const available=rows.filter(r=>r.availability_status!=='ARCHIVED'&&!r.reserved);
      const selected=available.find(r=>String(r.id)===mine);
      return <>
        {available.length ? <>
          <label className="stack">Что готовы отдать
            <select value={selected?mine:''} onChange={e=>setMine(e.target.value)}>
              <option value="">Выберите свою вещь</option>
              {available.map(r=><option value={r.id} key={r.id}>{r.title}</option>)}
            </select>
          </label>
          {selected&&selected.availability_status==='DRAFT'&&<p className="muted">Подбор обмена начнётся после одобрения вашей вещи.</p>}
          {mine&&!selected&&<p className="notice">Выбранная вещь стала недоступна для обмена. Выберите другую.</p>}
        </> : <div className="target-empty"><p className="muted">{total===0?'У вас пока нет вещей для обмена.':total<=limit?'Ваши вещи сейчас в резерве или архиве.':'На этой странице нет вещей, которые можно предложить.'}</p>
          <button type="button" className="secondary" onClick={createForTarget}>Добавить вещь</button></div>}
        <Pager page={page} onChange={n=>{setMine('');setPage(n);}} hasNext={offset+limit<total}/>
        {selected&&<WishEditor key={mine} env={env} fixedTarget={item} openItem={openItem} onSave={async wish=>{
          await post(`/api/items/${mine}/wishes`,wishBody(wish));setMine('');env.changed('Желание сохранено');
        }}/>}
      </>;
    }}</Result>
  </Disclosure>;
}
