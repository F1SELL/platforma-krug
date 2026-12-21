import React, { useEffect,useRef,useState } from 'react';
import {Plus,Search,ImageOff,ArrowUpRight,X,Shirt,Headphones,House,Dumbbell,BookOpen,Gamepad2,Music,Camera,Wrench,Backpack,Lamp,Bike,Leaf,Package} from 'lucide-react';
import {appPath,Action,conditions,desc,Disclosure,field,Form,Grid,label,money,named,note,number,Pager,Panel,Photos,post,positiveId,request,required,Result,select,amount,Status,Upload,useData,yesNo} from './ui.jsx';

const cardFields = (categories) => [
  field('title','Название',{required:true,maxLength:200}),
  select('categoryId','Категория',named(categories),{...required,as:'number'}),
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
    <button className="item-link" onClick={onOpen}>
      <div className="item-image">
        {hasPhoto ? <img src={appPath('/api/photos/'+item.photo_id)} alt="" loading="lazy" onError={()=>setBroken(true)}/> :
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

export function Catalog({mode,env,context}) {
  const mine=mode==='mine', pending=mode==='moderation';
  const [query,filter]=useState({});
  const [draftQuery,setDraftQuery]=useState('');
  const [draftCategory,setDraftCategory]=useState('');
  const [page,setPage]=useState(0);
  const [focus,setFocus]=useState(null);
  const [creating,setCreating]=useState(Boolean(mine&&context?.add));
  const params=new URLSearchParams({mine,pending,offset:page*50,...Object.fromEntries(Object.entries(query).filter(([,v])=>v))});
  const list=useData('/api/items?'+params,env.revision);
  function apply(event) {
    event.preventDefault();
    filter({query:draftQuery.trim(),categoryId:draftCategory});
    setPage(0);
  }
  function clear() {
    setDraftQuery(''); setDraftCategory(''); filter({}); setPage(0);
  }
  return <>
    {mine && <section className="create-section">
      <button className="create-toggle" type="button" aria-expanded={creating} onClick={()=>setCreating(v=>!v)}>
        <span className="create-icon"><Plus size={24} aria-hidden="true"/></span><span><strong>Добавить вещь</strong>
        <small>Создайте карточку для обмена</small></span><span className="create-arrow">{creating?<X size={20}/>:<ArrowUpRight size={20}/>}</span>
      </button>
      {creating && <div className="create-form"><Form fields={cardFields(env.categories)} button="Создать карточку" reset
        submit={b=>post('/api/items',b)} after={r=>{setCreating(false);setFocus(r.id);env.changed('Карточка создана. Добавьте фотографии и отправьте на проверку.');}}/></div>}
    </section>}
    <form className="catalog-toolbar" onSubmit={apply}>
      <label className="search-field">Поиск по названию<span className="search-input"><Search size={20} aria-hidden="true"/>
        <input value={draftQuery} onChange={e=>setDraftQuery(e.target.value)} placeholder="Например, рюкзак или лампа"/></span></label>
      <label>Категория<select aria-label="Категория" value={draftCategory} onChange={e=>setDraftCategory(e.target.value)}>
        <option value="">Все категории</option>{env.categories.map(c=><option key={c.id} value={c.id}>{c.name}</option>)}
      </select></label>
      <div className="filter-actions"><button type="submit">Найти вещи</button>
        {(query.query||query.categoryId) && <button type="button" className="secondary" onClick={clear}>Сбросить</button>}</div>
    </form>
    <Result state={list}>{rows=> <>
      <div className="catalog-results"><h2>{mine?'Ваши карточки':pending?'На модерации':'Доступные вещи'}</h2><span>Показано {rows.length}</span></div>
      {!rows.length ? <div className="empty-state"><Package size={32} strokeWidth={1.5}/><h3>{mine&&!query.query&&!query.categoryId?'У вас пока нет вещей':'Вещи по этому запросу не найдены'}</h3>
        <p>{mine&&!query.query&&!query.categoryId?'Добавьте вещь, которую готовы отдать.':'Попробуйте другой запрос или категорию.'}</p>
        {mine&&!query.query&&!query.categoryId?<button onClick={()=>setCreating(true)}>Добавить вещь</button>:<button className="secondary" onClick={clear}>Сбросить фильтры</button>}
      </div> : <div className={"card-grid"+(rows.some(item=>item.photo_id)?" with-photos":"")}>{rows.map(item=><ListingCard item={item} key={item.id} showStatus={mine||pending} showAvailability={mine} onOpen={()=>setFocus(item.id)}/>)}</div>}
      <Pager page={page} onChange={n=>{setPage(n);window.scrollTo({top:0,behavior:'auto'});}} hasNext={rows.length===50}/>
    </>}</Result>
    {focus && <Item key={focus} id={focus} env={env} close={()=>setFocus(null)} pending={pending}/>}
  </>;
}

const searchFields=[
  number('tolerance','Допуск по оценке', {...amount,value:20}),
  number('maxItems','Максимум вещей',{...positiveId,min:2,max:8,value:5}),
  number('confirmationHours','Срок согласия, ч',{...positiveId,max:720,value:48}),
];

function Item({id,env:outerEnv,close,pending}) {
  const [dialogNotice,setDialogNotice]=useState('');
  const env={...outerEnv,changed:message=>{
    setDialogNotice(message??'');
    outerEnv.changed(message);
  }};
  const details=useData('/api/items/'+id,env.revision);
  const [search,setSearch]=useState(null);
  const dialog=useRef(null);
  useEffect(()=>{
    const node=dialog.current;
    node.showModal();
    return ()=>{if(node.open) node.close();};
  },[]);
  return <dialog ref={dialog} className="item-dialog" aria-label="Карточка вещи" onCancel={event=>{event.preventDefault();close();}}>
    <div className="dialog-toolbar"><span>Карточка вещи</span><button type="button" className="secondary icon-button" aria-label="Закрыть карточку" onClick={close}><X size={21}/></button></div>
    <div className="dialog-content">{dialogNotice && <p className="notice" role="status">{dialogNotice}</p>}<Result state={details}>{({item,photos,wishes})=>{
      const owner=item.owner_id===env.actor.id;
      const draft=item.availability_status==='DRAFT';
      const open=item.availability_status==='AVAILABLE';
      return <>
        <h2 className="dialog-title">{item.title}</h2>
        <p className="item-description">{item.description}</p>
        <p className="meta">Вещь №{id} · {label(item.condition)} · {money(item.exchange_value ?? item.declared_value)} баллов · <Status value={item.moderation_status}/></p>
        {item.moderation_comment && <p className="alert">{item.moderation_comment}</p>}
        {item.reserved && <p className="notice">Вещь зарезервирована в действующем обмене. {owner?'Изменение желаний и новый подбор станут доступны после освобождения резерва.':'Вы можете сохранить желание на случай освобождения резерва.'}</p>}
        <Photos files={photos}/>
        {owner && draft && <Disclosure title="Фотографии и отправка на модерацию">
          <Upload path={`/api/items/${id}/photos`} after={()=>env.changed('Фотография добавлена')}/>
          <Form fields={cardFields([]).filter(f=>f.name!=='categoryId').map(f=>({...f,value:item[{declaredValue:'declared_value'}[f.name]??f.name]}))}
            button="Отправить на модерацию" submit={b=>post(`/api/items/${id}/submit`,b)} after={()=>env.changed('Карточка отправлена')}/>
        </Disclosure>}
        {env.has('ADMIN') && pending && <Disclosure title="Решение модерации">
          <Form fields={[select('approved','Одобрить карточку',yesNo,{...required,as:'boolean'}),
            number('value','Итоговая оценка',{step:0.01,value:item.declared_value}),note('note','Комментарий к решению')]}
            button="Сохранить решение" submit={b=>post(`/api/items/${id}/moderation`,b)}
            after={()=>{close();env.changed('Решение модерации сохранено');}}/>
        </Disclosure>}
        {owner && (open||draft) && <Disclosure title="Желания для этой вещи">
          <Grid rows={wishes} columns={[['id','№'],['category_id','Категория',v=>env.categories.find(c=>c.id===v)?.name??v],
            ['target_item_id','Конкретная вещь'],desc('status','Состояние'),['actions','Управление',(_,w)=>w.status==='ACTIVE' && !item.reserved &&
              <Action run={()=>request(`/api/items/${id}/wishes/${w.id}`,'DELETE')} after={()=>env.changed('Желание отменено')}>Отменить желание</Action>]]}/>
          {!item.reserved && <WishForm itemId={id} env={env}/>}
        </Disclosure>}
        {!owner && open && env.has('PARTICIPANT') && <TargetWish item={item} env={env}/>}
        {open && !item.reserved && (owner || env.has('ADMIN')) && <Disclosure title="Подбор кругового обмена">
          <Form fields={searchFields} button="Проверить возможные циклы" submit={async b=>{
            await post(`/api/exchanges/candidates/${id}`,b);
            return request(`/api/exchanges/cycles/${id}?tolerance=${b.tolerance}&maxItems=${b.maxItems}`);
          }} after={setSearch}/>
          {search && (search.length ? <>
            <p className="muted">{search.length===100?'Показаны первые 100 подходящих циклов.':`Найдено циклов: ${search.length}`} При предложении система учитывает очередь желаний.</p>
            <ul className="cycle-list">{search.map((row,i)=>
              <li key={i}>{(row.itemTitles ?? row.itemIds ?? row.items ?? []).join(' → ')} ↻</li>)}</ul>
          </> : <p>Пока подходящего замкнутого обмена нет.</p>)}
          <Form fields={searchFields} button="Предложить обмен" submit={b=>post(`/api/exchanges/proposals/${id}`,b)}
            after={r=>r.chainId ? env.go('exchanges',r.chainId,'Предложение отправлено участникам') : env.changed('Пока нет доступного цикла')}/>
        </Disclosure>}
      </>;
    }}</Result></div>
  </dialog>;
}
function WishForm({itemId,env,target}) {
  return <Form fields={[
    ...(target ? [] : [select('categoryId','Желаемая категория',named(env.categories),{...required,as:'number'}),
      number('targetItemId','Номер конкретной вещи',{min:1,step:1})]),
    select('desiredCondition','Желаемое состояние',conditions),
    number('minValue','Оценка от',{step:0.01}),number('maxValue','Оценка до',{step:0.01}),
    field('city','Город',{maxLength:120}),
    field('acceptsPoints','Допускаю компенсацию баллами',{type:'checkbox'}),
  ]} button="Сохранить желание" submit={b=>post(`/api/items/${itemId}/wishes`,target ? {...b,categoryId:target.category_id,targetItemId:target.id}:b)}
    after={()=>env.changed('Желание добавлено')} reset/>;
}
function TargetWish({item,env}) {
  const [mine,setMine]=useState('');
  const offers=useData('/api/items?mine=true',env.revision);
  return <Disclosure title="Хочу именно эту вещь">
    <Result state={offers}>{rows=><>
      <label className="stack">Что готовы отдать
        <select aria-label="Что готовы отдать" value={mine} onChange={e=>setMine(e.target.value)}>
          <option value="">Выберите свою вещь</option>
          {rows.filter(r=>r.availability_status!=='ARCHIVED' && !r.reserved).map(r=><option value={r.id} key={r.id}>{r.title}</option>)}
        </select>
      </label>
      {mine && <WishForm env={env} itemId={mine} target={item}/>}
    </>}</Result>
  </Disclosure>;
}
