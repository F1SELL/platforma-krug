import React, { useEffect,useRef,useState } from 'react';
import {Plus,Search,ImageOff,ArrowUpRight,X,Shirt,Headphones,House,Dumbbell,BookOpen,Gamepad2,Music,Camera,Wrench,Backpack,Lamp,Bike,Leaf,Package} from 'lucide-react';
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

function ListingCard({item,showStatus,showAvailability,onOpen}) {
  const Icon=categoryIcons[item.category_id]??Package;
  const [broken,setBroken]=useState(false);
  const hasPhoto=item.photo_id && !broken;
  return <article className={'item-card'+(hasPhoto?' has-photo':'')}>
    <button className="item-link" type="button" onClick={onOpen}>
      <div className="item-image">
        {hasPhoto ? <img src={appPath('/api/photos/'+item.photo_id)} alt="" loading="lazy" onError={()=>setBroken(true)} onLoad={e=>{if(e.currentTarget.naturalWidth<=1||e.currentTarget.naturalHeight<=1) setBroken(true);}}/> :
          <span className="item-placeholder"><Icon size={26} strokeWidth={1.5} aria-hidden="true"/></span>}
      </div>
      <div className="item-text">
        <div className="item-category">{item.category}</div>
        <h2>{item.title}</h2>
        <div className="item-condition">{label(item.condition)??'Состояние не указано'}</div>
        <div className="item-meta">
          <span className="item-price">{money(item.exchange_value ?? item.declared_value)} <small>баллов</small></span>
          {showStatus && <Status value={item.moderation_status}/>}
          {showAvailability && <Status value={item.availability_status}/>}
          {item.reserved && <span className="pill attention">В резерве</span>}
        </div>
        <div className="item-bottom">
          <span>{hasPhoto?(item.demo_photo?'Демо-фото':'Открыть карточку'):<><ImageOff size={14} aria-hidden="true"/> Без фото</>}</span>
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
  return <form className="catalog-toolbar catalog-filters" onSubmit={apply}>
    <label className="search-field">Поиск по названию и описанию<span className="search-input"><Search size={20} aria-hidden="true"/>
      <input maxLength={150} value={draft.query} onChange={set('query')} placeholder="Например, настольная лампа"/></span></label>
    <label>Категория<CategorySelect categories={categories} value={draft.categoryId} all="Все категории" onChange={set('categoryId')}/></label>
    <label>Состояние<ConditionSelect value={draft.condition} onChange={set('condition')}/></label>
    <div className="catalog-value-range">
      <label>Оценка от<input type="number" min="0" max="9999999999.99" step="0.01" value={draft.minValue} onChange={set('minValue')} placeholder="0"/></label>
      <label>Оценка до<input type="number" min={draft.minValue||0} max="9999999999.99" step="0.01" value={draft.maxValue} onChange={set('maxValue')}/></label>
    </div>
    <label>Сортировка<select value={draft.sort} onChange={set('sort')}>
      {sorts.map(([v,t])=><option key={v} value={v}>{t}</option>)}
    </select></label>
    <div className="filter-actions"><button type="submit">Найти вещи</button>
      {(selected.length>0 || Object.keys(draft).some(k=>draft[k]!==initialFilters[k])) &&
        <button type="button" className="secondary" onClick={clear}>Сбросить</button>}</div>
    {selected.length>0 && <div className="selected-filters" aria-label="Применённые фильтры">
      {selected.map((v,i)=><span className="pill neutral" key={i}>{v}</span>)}
    </div>}
  </form>;
}

export function Catalog({mode,env,context,focus:routeFocus}) {
  const mine=mode==='mine', pending=mode==='moderation';
  const [query,filter]=useState(initialFilters);
  const [draft,setDraft]=useState(initialFilters);
  const [page,setPage]=useState(0);
  const [focus,setFocus]=useState(routeFocus??null);
  const [creating,setCreating]=useState(Boolean(mine&&context?.add));
  useEffect(()=>setFocus(routeFocus??null),[routeFocus]);
  useEffect(()=>{if(mine&&context?.add) setCreating(true);},[mine,context]);
  const params=new URLSearchParams({mine,pending,offset:page*PAGE_SIZE,...activeParams(query)});
  const list=useData('/api/items/search?'+params,env.revision);
  function apply(event) {
    event.preventDefault();
    filter({...draft,query:draft.query.trim()});
    setPage(0);
  }
  function clear() {
    setDraft(initialFilters); filter(initialFilters); setPage(0);
  }
  function closeFocus() {
    setFocus(null);
    if(routeFocus){
      const back=context?.returnTo;
      if(back) env.go(back.page,back.focus??null,null,back.section?{section:back.section}:undefined);
      else env.go(mode);
    }
  }
  const noFilters=Object.keys(query).every(k=>query[k]===initialFilters[k]);
  return <>
    {mine && <section className="create-section">
      <button className="create-toggle" type="button" aria-expanded={creating} onClick={()=>setCreating(v=>!v)}>
        <span className="create-icon"><Plus size={24} aria-hidden="true"/></span><span><strong>Добавить вещь</strong>
        <small>Создайте карточку для обмена</small></span><span className="create-arrow">{creating?<X size={20}/>:<ArrowUpRight size={20}/>}</span>
      </button>
      {creating && <div className="create-form"><CreatePublication env={env} openItem={setFocus}
        after={id=>{setCreating(false);setFocus(id);setPage(0);env.changed('Карточка отправлена на модерацию.');}}/></div>}
    </section>}
    <FilterBar draft={draft} update={setDraft} applied={query} apply={apply} clear={clear} categories={env.categories}/>
    <Result state={list}>{({items:rows,total,limit,offset})=> <>
      <div className="catalog-results"><h2>{mine?'Ваши карточки':pending?'На модерации':'Доступные вещи'}</h2><span role="status">Найдено {total} · Показано {rows.length}</span></div>
      {!rows.length ? <div className="empty-state"><Package size={32} strokeWidth={1.5}/><h3>{mine&&total===0&&noFilters?'У вас пока нет вещей':'Вещи по этому запросу не найдены'}</h3>
        <p>{mine&&total===0&&noFilters?'Добавьте вещь, которую готовы отдать.':'Попробуйте другой запрос или категорию.'}</p>
        {mine&&total===0&&noFilters?<button onClick={()=>setCreating(true)}>Добавить вещь</button>:<button className="secondary" onClick={clear}>Сбросить фильтры</button>}
      </div> : <div className={"card-grid"+(rows.some(item=>item.photo_id)?" with-photos":"")}>{rows.map(item=><ListingCard item={item} key={item.id} showStatus={mine||pending} showAvailability={mine} onOpen={()=>setFocus(item.id)}/>)}</div>}
      <Pager page={page} onChange={n=>{setPage(n);window.scrollTo({top:0,behavior:'auto'});}} hasNext={offset+limit<total}/>
    </>}</Result>
    {focus && <Item key={focus} id={focus} env={env} close={closeFocus} pending={pending}/>}
  </>;
}

function CreatePublication({env,openItem,after}) {
  const [wishes,setWishes]=useState([]);
  const [editing,setEditing]=useState(null);
  const [files,setFiles]=useState([]);
  const [previews,setPreviews]=useState([]);
  const [open,setOpen]=useState(true);
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  useEffect(()=>{
    const urls=files.map(file=>URL.createObjectURL(file));
    setPreviews(urls);
    return ()=>urls.forEach(url=>URL.revokeObjectURL(url));
  },[files]);
  async function submit(event) {
    event.preventDefault();
    if (editing!==null || busy) return;
    setError('');
    if (!files.length) {setError('Добавьте хотя бы одну фотографию');return;}
    if (files.some(file=>file.size>8*1024*1024)||files.reduce((sum,file)=>sum+file.size,0)>8*1024*1024) {
      setError('Выберите фотографии общим размером до 8 МБ');return;
    }
    const fields=new FormData(event.currentTarget);
    const card={title:fields.get('title'),categoryId:Number(fields.get('categoryId')),description:fields.get('description'),
      condition:fields.get('condition'),declaredValue:Number(fields.get('declaredValue')),wishes:wishes.map(wishBody),openToOffers:open};
    const form=new FormData();
    form.append('card',new Blob([JSON.stringify(card)],{type:'application/json'}));
    files.forEach(file=>form.append('files',file));
    setBusy(true);
    try {const result=await post('/api/items/publish',form);after(result.id);}
    catch(e){setError(e.message);}
    finally{setBusy(false);}
  }
  return <div className="publication">
    <form id="publication-card" className="form" onSubmit={submit}>
      <div className="fields">
        <label>Название<input name="title" required maxLength={200}/></label>
        <label>Категория<CategorySelect name="categoryId" categories={env.categories} required/></label>
        <label>Описание<textarea name="description" required maxLength={4000} rows={3}/></label>
        <label>Состояние<ConditionSelect name="condition" required all="Выберите состояние"/></label>
        <label>Оценка в баллах<input type="number" name="declaredValue" required min="0" max="9999999999.99" step="0.01"/></label>
      </div>
      <label>Фотографии (хотя бы одна)<input type="file" name="file" accept="image/png,image/jpeg,image/webp" multiple required
        onChange={e=>setFiles(Array.from(e.target.files))}/></label>
      <p className="muted">PNG, JPEG или WebP. До 8 МБ суммарно.</p>
      {!!files.length && <div className="photos">{previews.map((url,i)=><img key={url} src={url} alt={files[i]?.name??'Фотография вещи'}/>)}</div>}
    </form>
    <section className="publication-wishes">
      <h3>Что хотите получить</h3>
      <p className="muted">Можно указать до пяти вещей или категорий. Желания добавляются по вашему выбору.</p>
      <WishRows wishes={wishes} env={env} openItem={openItem} edit={editing===null&&!busy?i=>setEditing(i):null} remove={editing===null&&!busy?i=>setWishes(old=>old.filter((_,idx)=>idx!==i)):null}/>
      {editing!==null ? <WishEditor key={editing} env={env} openItem={openItem} initial={wishes[editing]} onCancel={()=>setEditing(null)}
        onSave={wish=>{setWishes(old=>editing===old.length?[...old,wish]:old.map((w,i)=>i===editing?wish:w));setEditing(null);}}/> :
        wishes.length<5 && <button className="secondary" type="button" disabled={busy} onClick={()=>setEditing(wishes.length)}>Добавить желание</button>}
      <label className="check offer-setting"><input type="checkbox" checked={open} onChange={e=>setOpen(e.target.checked)}/>
        Рассматривать другие предложения, если нет явных желаний</label>
    </section>
    {error && <p className="alert" role="alert">{error}</p>}
    <button type="submit" form="publication-card" disabled={busy||editing!==null}>{busy?'Отправка…':'Отправить на модерацию'}</button>
  </div>;
}

const wishBody=wish=>({categoryId:Number(wish.categoryId),targetItemId:wish.target?.id??null,desiredCondition:wish.desiredCondition||null});
function wishFromRow(row) {
  return {categoryId:row.category_id,desiredCondition:row.desired_condition,target:row.target_item_id ? {
    id:row.target_item_id,title:row.target_title,photo_id:row.target_photo_id,category_id:row.category_id,visible:row.target_visible
  } : null};
}
function ItemThumbnail({item}) {
  const [broken,setBroken]=useState(false);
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
  const [page,setPage]=useState(0);
  const [category,setCategory]=useState('');
  const params=new URLSearchParams({excludeMine:true,query,offset:page*PAGE_SIZE,...(category?{categoryId:category}:{})});
  const state=useData('/api/items/search?'+params,env.revision);
  function search(){setQuery(draft.trim());setPage(0);}
  return <div className="target-picker">
    <div className="target-picker-filters">
      <label>Поиск вещи<input maxLength={150} value={draft} placeholder="Название или описание" onChange={e=>setDraft(e.target.value)}
        onKeyDown={e=>{if(e.key==='Enter'){e.preventDefault();search();}}}/></label>
      <label>Категория поиска<CategorySelect categories={env.categories} value={category} all="Все категории" onChange={e=>{setCategory(e.target.value);setPage(0);}}/></label>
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
function WishEditor({initial,env,onSave,onCancel,openItem,fixedTarget}) {
  const [type,setType]=useState(initial?.target||fixedTarget?'item':'category');
  const [category,setCategory]=useState(initial?.categoryId??'');
  const [target,setTarget]=useState(fixedTarget??initial?.target??null);
  const [condition,setCondition]=useState(initial?.desiredCondition??'');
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
      <button className={type==='category'?'':'secondary'} type="button" aria-pressed={type==='category'} onClick={()=>setType('category')}>Категория</button>
      <button className={type==='item'?'':'secondary'} type="button" aria-pressed={type==='item'} onClick={()=>setType('item')}>Конкретная вещь</button>
    </div>}
    {type==='category'?<label>Желаемая категория<CategorySelect categories={env.categories} value={category} onChange={e=>setCategory(e.target.value)}/></label>:
      <>{target&&<div className="wish-row selected-target"><ItemThumbnail key={target.id} item={target}/>
        <div className="wish-summary"><strong>{target.title??'Вещь недоступна'}</strong>{target.visible!==false&&target.title&&
          <button type="button" className="text-button" onClick={()=>openItem(target.id)}>Открыть карточку</button>}</div>
        {!fixedTarget&&<button type="button" className="secondary" onClick={()=>setTarget(null)}>Изменить выбор</button>}
      </div>}{!fixedTarget&&(!target||target.visible===false)&&<TargetPicker env={env} selected={target} selectTarget={setTarget} openItem={openItem}/>}</>}
    <label>Желаемое состояние<ConditionSelect value={condition} onChange={e=>setCondition(e.target.value)}/></label>
    <p className="muted">Вещи в другом состоянии также могут подойти для обмена.</p>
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
        const draft=item.availability_status==='DRAFT';
        const open=item.availability_status==='AVAILABLE';
        const underReview=draft&&item.moderation_status==='PENDING'&&item.moderation_comment==null;
        const target={...item,photo_id:photos[0]?.id,visible:true};
        return <>
          <h2 className="dialog-title">{item.title}</h2>
          <p className="meta">{label(item.condition)} · <strong>{money(item.exchange_value ?? item.declared_value)} баллов</strong> · <Status value={item.moderation_status}/></p>
          <Photos files={photos}/>
          <p className="item-description">{item.description}</p>
          {item.moderation_comment && <p className="alert">{item.moderation_comment}</p>}
          {item.reserved && <p className="notice">Вещь зарезервирована в действующем обмене.</p>}
          {item.availability_status==='ARCHIVED'&&<p className="muted">Вещь в архиве</p>}
          {owner&&!preview&&underReview&&<p className="notice">Карточка отправлена на модерацию.</p>}
          {owner && !preview && draft && !underReview && <Disclosure title="Фотографии и отправка на модерацию">
            <Upload path={`/api/items/${id}/photos`} after={()=>env.changed('Фотография добавлена')}/>
            <Form fields={cardFields([]).filter(f=>f.name!=='categoryId').map(f=>({...f,value:item[{declaredValue:'declared_value'}[f.name]??f.name]}))}
              button="Отправить на модерацию" submit={b=>post(`/api/items/${id}/submit`,b)} after={()=>env.changed('Карточка отправлена')}/>
          </Disclosure>}
          {env.has('ADMIN') && pending && !preview && underReview && <Disclosure title="Решение модерации">
            <Form fields={[select('approved','Одобрить карточку',yesNo,{...required,as:'boolean'}),
              number('value','Итоговая оценка',{step:0.01,value:item.declared_value}),note('note','Комментарий к решению')]}
              button="Сохранить решение" submit={b=>post(`/api/items/${id}/moderation`,b)}
              after={()=>{close();env.changed('Решение модерации сохранено');}}/>
          </Disclosure>}
          {owner && !preview && (open||draft) && <Disclosure title="Желания для этой вещи">
            <WishManager id={id} env={env} wishes={wishes} openToOffers={openToOffers} reserved={item.reserved} openItem={setPreviewId}/>
          </Disclosure>}
          {!owner&&!preview&&open&&!item.reserved&&env.has('PARTICIPANT')&&<TargetWish item={target} env={env} openItem={setPreviewId}/>}
          {open&&!item.reserved&&!preview&&env.has('ADMIN')&&<Disclosure title="Подбор кругового обмена">
            <p className="muted">Система автоматически подбирает обмены для опубликованных вещей с учётом желаний и оценки.</p>
            <Action run={()=>request(`/api/exchanges/cycles/${id}`)} after={setSearch}>Проверить возможные циклы</Action>
            {search && (search.length ? <>
              <p className="muted">{search.length===100?'Показаны первые 100 подходящих циклов.':`Найдено циклов: ${search.length}`}</p>
              <ul className="cycle-list">{search.map((row,i)=><li key={i}>{(row.itemTitles??[]).join(' → ')} ↻</li>)}</ul>
            </> : <p>Пока подходящего замкнутого обмена нет.</p>)}
            <Action run={()=>post(`/api/exchanges/proposals/${id}`,{})}
              after={r=>r.chainId ? env.go('exchanges',r.chainId,'Предложение отправлено участникам') : env.changed('Пока нет доступного цикла')}>Предложить обмен</Action>
          </Disclosure>}
        </>;
      }}</Result></div>
    </dialog>
    {previewId&&<Item key={previewId} id={previewId} env={env} close={()=>setPreviewId(null)} preview/>}
  </>;
}
function WishManager({id,env,wishes,openToOffers,reserved,openItem}) {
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
  return <div className="wish-manager">
    {!active.length&&<p className="muted">Нет активных явных желаний.</p>}
    <WishRows env={env} wishes={active.map(w=>({...wishFromRow(w),id:w.id}))} openItem={openItem}
      edit={!reserved&&!busy&&!editing ? i=>setEditing(active[i]) : null} remove={!reserved&&!busy&&!editing ? i=>remove(active[i]) : null}/>
    {!reserved&&(editing ? <WishEditor key={editing.id??'new'} initial={editing.id?wishFromRow(editing):null} env={env} openItem={openItem}
      onCancel={()=>setEditing(null)} onSave={async wish=>{
        const path=`/api/items/${id}/wishes`;
        if(editing.id) await request(`${path}/${editing.id}`,'PUT',wishBody(wish));
        else await post(path,wishBody(wish));
        setEditing(null);env.changed(editing.id?'Желание заменено':'Желание добавлено');
      }}/> : active.length<5&&<button className="secondary" type="button" onClick={()=>setEditing({})}>Добавить желание</button>)}
    <label className="check offer-setting"><input type="checkbox" checked={Boolean(openToOffers)} disabled={reserved||busy||Boolean(editing)}
      onChange={e=>changeOpen(e.target.checked)}/>Рассматривать другие предложения, если нет явных желаний</label>
    {error&&<p className="alert" role="alert">{error}</p>}
    {wishes.some(w=>w.status!=='ACTIVE')&&<details className="past-wishes"><summary>Прошлые желания</summary><ul>
      {wishes.filter(w=>w.status!=='ACTIVE').map(w=><li key={w.id}>
        {w.target_item_id?(w.target_title??'Конкретная вещь недоступна'):(env.categories.find(c=>c.id===w.category_id)?.name??'Категория недоступна')}
        {' '}<Status value={w.status}/></li>)}
    </ul></details>}
  </div>;
}
function TargetWish({item,env,openItem}) {
  const [mine,setMine]=useState('');
  const [page,setPage]=useState(0);
  const offers=useData('/api/items/search?mine=true&offset='+(page*PAGE_SIZE),env.revision);
  return <Disclosure title="Хочу именно эту вещь">
    <Result state={offers}>{({items:rows,offset,limit,total})=><>
      <label className="stack">Что готовы отдать
        <select value={mine} onChange={e=>setMine(e.target.value)}>
          <option value="">Выберите свою вещь</option>
          {rows.filter(r=>r.availability_status!=='ARCHIVED'&&!r.reserved).map(r=><option value={r.id} key={r.id}>{r.title}</option>)}
        </select>
      </label>
      <Pager page={page} onChange={n=>{setMine('');setPage(n);}} hasNext={offset+limit<total}/>
      {mine&&<WishEditor key={mine} env={env} fixedTarget={item} openItem={openItem} onSave={async wish=>{
        await post(`/api/items/${mine}/wishes`,wishBody(wish));setMine('');env.changed('Желание добавлено');
      }}/>}
    </>}</Result>
  </Disclosure>;
}
