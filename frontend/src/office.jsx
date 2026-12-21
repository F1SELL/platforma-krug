import React,{useState} from 'react';
import {Action,amount,date,desc,Disclosure,field,Form,Grid,label,money,named,note,number,Pager,Panel,Photos,pickupPointLabel,post,positiveId,request,required,Result,rowsTime,select,Status,Upload,useData,yesNo} from './ui.jsx';

const claimFields=[field('reason','Краткая причина',{...required,maxLength:200}),note('description','Подробности',{maxLength:4000})];
function ClaimEditor({env,context}) {
  const [page,setPage]=useState(0);
  const [chain,setChain]=useState(context?.chainId??null);
  const [transfer,setTransfer]=useState(context?.transferId??'');
  const staff=env.has('OPERATOR')||env.has('ADMIN');
  const exchanges=useData(!chain?'/api/exchanges?section=claimable&offset='+page*50:null,env.revision);
  const detail=useData(chain?'/api/exchanges/'+chain:null,env.revision);
  const data=detail.data;
  const mine=data?.links.find(link=>link.offered_owner_id===env.actor.id);
  const selected=data?.transfers.find(t=>t.id===Number(transfer));
  return <>
    {!chain ? <Result state={exchanges}>{rows=><>
      {rows.length ? <label>Обмен
        <select value="" onChange={event=>setChain(Number(event.target.value))}>
          <option value="" disabled>Выберите обмен</option>
          {rows.map(r=><option key={r.id} value={r.id}>№{r.id} · {r.offered_title ? r.offered_title+' → '+r.desired_title : r.links+' вещей'} · {label(r.status)}</option>)}
        </select>
      </label> : <p className="muted">{page?'На этой странице больше нет обменов.':'Сейчас нет обменов для обращения. Претензию можно подать после подтверждения обмена и в течение суток после завершения.'}</p>}
      <Pager page={page} hasNext={rows.length===50} onChange={setPage}/>
    </>}</Result> : <>
      <div className="meta"><b>Обмен №{chain}</b>
        <button type="button" className="text-button" onClick={()=>{setChain(null);setTransfer('');}}>Выбрать другой обмен</button>
      </div>
      <Result state={detail}>{({transfers})=><>
        {mine && <p>Вы отдаёте «{mine.offered_title}» и получаете «{mine.desired_title}».</p>}
        <label>К чему относится обращение
          <select value={selected?.id??''} onChange={event=>setTransfer(event.target.value)}>
            <option value="">Ко всему обмену</option>
            {transfers.map(t=><option key={t.id} value={t.id}>{t.title} · {t.sender_id===env.actor.id?'вы отдаёте':t.recipient_id===env.actor.id?'вы получаете':'передача №'+t.id}</option>)}
          </select>
        </label>
      </>}</Result>
    </>}
    <Form fields={[...(staff?[select('type','Тип обращения',['CLAIM','INCIDENT'],{...required,value:env.has('OPERATOR')&&!env.has('PARTICIPANT')?'INCIDENT':'CLAIM'})]:[]),...claimFields]}
      button="Отправить обращение" disabled={!data || !!detail.error}
      submit={b=>post('/api/disputes',{type:'CLAIM',...b,chainId:chain,transferId:selected?.id??null})}
      after={r=>env.go('disputes',r.id,'Обращение принято')}/>
  </>;
}

export function Disputes({env,focus,context}) {
  const [page,setPage]=useState(0);
  const claims=useData(focus?null:'/api/disputes?offset='+page*50,env.revision);
  if (focus) return <>
    <button className="secondary back-link" onClick={()=>env.go('disputes')}>К списку обращений</button>
    <DisputeDetail key={focus} id={focus} env={env}/>
  </>;
  return <>
    {(env.has('PARTICIPANT')||env.has('OPERATOR')||env.has('ADMIN')) &&
      <details className="disclosure" key={[context?.chainId,context?.transferId].join('-')} open={!!context?.chainId}>
        <summary>Открыть обращение</summary>
        <ClaimEditor env={env} context={context}/>
      </details>}
    <Panel title="Обращения">
      <Result state={claims}>{rows=><>
        {!rows.length && <p className="muted">{page?'На этой странице больше нет обращений.':'Здесь появятся обращения и решения по ним.'}</p>}
        {rows.map(row=><button type="button" key={row.id} className="claim-row" onClick={()=>env.go('disputes',row.id)}>
          <span><small>{label(row.dispute_type)} №{row.id} · Обмен №{row.chain_id} · {date(row.opened_at)}</small>
            <strong>{row.reason}</strong></span>
          <Status value={row.status}/>
        </button>)}
        <Pager page={page} hasNext={rows.length===50} onChange={setPage}/>
      </>}</Result>
    </Panel>
  </>;
}
function DisputeDetail({id,env}) {
  const detail=useData('/api/disputes/'+id,env.revision);
  const [outcome,setOutcome]=useState('');
  return <Panel title={'Обращение №'+id}><Result state={detail}>{({dispute:d,votes,photos,arbiters})=>{
    const appeal=d.dispute_type==='APPEAL';
    const open=['OPEN','IN_REVIEW'].includes(d.status);
    const owner=env.actor.id===d.opened_by;
    const assigned=env.actor.id===d.responsible_arbiter_id;
    return <>
      <div className="meta"><Status value={d.status}/><span>{label(d.dispute_type)}</span>
        {d.can_view_chain ? <button className="text-button" onClick={()=>env.go('exchanges',d.chain_id)}>Обмен №{d.chain_id}</button>
          : <span>Обмен №{d.chain_id}</span>}
      </div>
      <h3>{d.reason}</h3><p>{d.description}</p>
      {appeal && <p>Решение по обращению №{d.parent_dispute_id} — {label(d.original_outcome)}. {d.original_decision}</p>}
      {d.decision_text && <p><b>{label(d.outcome)}.</b> {d.decision_text} {d.compensation_amount && `Компенсация ${d.compensation_amount} баллов.`}</p>}
      {d.appeal_id && <p>Апелляция №{d.appeal_id} · {label(d.appeal_status)} {d.appeal_outcome&&label(d.appeal_outcome)}
        {d.can_view_appeal &&
          <> <button className="text-button" onClick={()=>env.go('disputes',d.appeal_id)}>Открыть апелляцию</button></>}
      </p>}
      {!appeal && !d.appeal_id && d.within_deadline && <p>Апелляцию можно подать до {date(d.appeal_deadline)}.</p>}
      {d.await_arrival && !d.settled && <p className="muted">Исполнить решение можно после окончания перевозки.</p>}
      {d.settled && <p className="notice">Решение исполнено</p>}
      {d.can_view_evidence ? <Photos files={photos}/> : <p className="muted">Фотографии станут доступны после назначения.</p>}
      {open && (owner||assigned||env.has('ADMIN')) && <Upload path={`/api/disputes/${id}/photos`} after={()=>env.changed('Доказательство добавлено')}/>}
      {open && !appeal && env.has('ADMIN') && <Disclosure title="Назначить арбитра">
        {arbiters.length ? <Form fields={[select('arbiterId','Арбитр',arbiters.map(a=>[a.id,a.full_name+' · №'+a.id]),{...required,as:'number',value:d.responsible_arbiter_id})]} button="Назначить"
          submit={b=>post(`/api/disputes/${id}/assign`,b)} after={()=>env.changed('Арбитр назначен')}/>
          : <p>Нет доступных арбитров, которые не участвуют в этом обмене.</p>}
      </Disclosure>}
      {d.can_take &&
        <Action run={()=>post(`/api/disputes/${id}/assign`)} after={()=>env.changed('Обращение принято в работу')}>Взять в работу</Action>}
      {open && !appeal && assigned && env.has('ARBITER') && <Disclosure title="Вынести решение">
        <Form fields={[select('outcome','Решение',['CONTINUE',...(d.return_possible?['RETURN']:[]),...(d.can_compensate?['COMPENSATE']:[]),'DISMISS'],
            {...required,value:outcome,onChange:e=>setOutcome(e.target.value)}),
          note('explanation','Обоснование',{required:true,maxLength:4000}),...(outcome==='COMPENSATE'?[number('compensation','Баллы компенсации',{...required,min:0.01,step:0.01})]:[])]}
          button="Записать решение" submit={b=>post(`/api/disputes/${id}/resolve`,b)}
          after={()=>env.changed('Решение записано')}/>
      </Disclosure>}
      {d.can_appeal && <Disclosure title="Подать апелляцию">
        <Form fields={claimFields} button="Подать апелляцию" submit={b=>post(`/api/disputes/${id}/appeal`,b)}
          after={r=>env.go('disputes',r.id,'Апелляция зарегистрирована')}/>
      </Disclosure>}
      {appeal && <Grid rows={votes} columns={[['arbiter_id','Арбитр'],['decision','Голос'],['comment','Обоснование'],['voted_at','Дата',date]]}/>}
      {d.can_vote && <Disclosure title="Голосование по апелляции">
        <Form fields={[select('decision','Голос',['UPHOLD','REVERSE','PARTIAL'],required),note('note','Комментарий')]}
          button="Отправить голос" submit={b=>post(`/api/disputes/${id}/votes`,b)} after={r=>r.status==='RESOLVED'?env.go('disputes',null,'Голос учтён. Голосование завершено'):env.changed('Голос учтён')}/>
      </Disclosure>}
      {d.can_settle &&
        <Action run={()=>post(`/api/disputes/${id}/settle`)} after={()=>env.changed('Исполнение решения зафиксировано')}>Исполнить решение</Action>}
    </>;
  }}</Result></Panel>;
}

const profileActions={
  PROFILE_UPDATED:'Обновлены данные профиля', ROLE_GRANTED:'Назначена роль', ROLE_REVOKED:'Отозвана роль',
  REGISTRATION_PENDING:'Запрошена регистрация', EMAIL_VERIFIED:'Почта подтверждена',
  ACCOUNT_ACTIVE:'Доступ восстановлен', ACCOUNT_BLOCKED:'Доступ ограничен', VERIFICATION_RESENT:'Запрошено новое письмо',
};

export function Profile({env,context}) {
  const profile=useData('/api/profile',env.revision);
  const back=context?.returnTo;
  return <Panel title="Личные данные"><Result state={profile}>{({profile:p,history,roles})=><>
    <p>{p.email} · {roles.map(label).join(', ')}</p>
    <ProfileEditor profile={p} env={env}/>
    {back && <button type="button" className="secondary" onClick={()=>env.go(back.page,back.focus??null)}>
      {back.page==='exchanges'&&back.focus?'Вернуться к обмену':'Вернуться назад'}
    </button>}
    <Disclosure title="Изменения профиля">
      <Grid rows={history} columns={[[ 'action_code','Действие',v=>profileActions[v]??'Изменены данные аккаунта'],rowsTime]}/>
    </Disclosure>
  </>}</Result></Panel>;
}

function ProfileEditor({profile:p,env}) {
  const [query,setQuery]=useState('');
  const [selected,setSelected]=useState(p.default_pickup_point_id??'');
  const search=query.trim().toLocaleLowerCase('ru');
  const selectedPoint=env.points.find(point=>point.id===Number(selected));
  const matches=env.points.filter(point=>pickupPointLabel(point).toLocaleLowerCase('ru').includes(search));
  const points=selectedPoint&&!matches.includes(selectedPoint)?[selectedPoint,...matches]:matches;
  const unavailable=!!selected && !selectedPoint;
  return <Form fields={[field('fullName','Имя',{required:true,value:p.full_name,maxLength:200}),
      field('phone','Телефон',{type:'tel',value:p.phone,maxLength:30})]}
      button="Сохранить профиль" submit={b=>request('/api/profile','PATCH',
        env.pickupReady && !unavailable ? {...b,pickupPointId:selected?Number(selected):null} : b)}
      disabled={!env.pickupReady && String(selected)!==String(p.default_pickup_point_id??'')}
      after={()=>env.changed('Профиль обновлён')}>
    <h3>Где вам удобно получать и сдавать вещи</h3>
    <p className="muted">Пункт изменится только для будущих обменов. Уже согласованные адреса останутся прежними.</p>
    <div className="point-fields">
      <label>Поиск пункта по городу или адресу
        <input type="search" value={query} onChange={e=>setQuery(e.target.value)} placeholder="Название, город или улица"/>
      </label>
      <label>Пункт выдачи по умолчанию
        <select disabled={!env.pickupReady} value={selected} onChange={e=>setSelected(e.target.value)}>
          <option value="">Не выбран</option>
          {unavailable && <option value={selected} disabled>{env.pickupReady?'Пункт недоступен':'Загрузка…'}</option>}
          {points.map(point=><option key={point.id} value={point.id}>{pickupPointLabel(point)}</option>)}
        </select>
      </label>
    </div>
    {env.pickupReady && search && <p className="muted" role="status">{matches.length?'Найдено пунктов — '+matches.length+'. Выберите подходящий из списка.':'Ничего не найдено. Проверьте город или название улицы.'}</p>}
    {env.pickupReady && unavailable && <p className="alert">Прежний пункт недоступен. Выберите новый для будущих обменов.</p>}
    {selectedPoint && <p className="point-address"><strong>{selectedPoint.name}</strong> · {selectedPoint.city}, {selectedPoint.address}</p>}
  </Form>;
}

function operationId() {
  if (crypto.randomUUID) return crypto.randomUUID();
  const bytes=crypto.getRandomValues(new Uint8Array(16));
  bytes[6]=(bytes[6]&15)|64;
  bytes[8]=(bytes[8]&63)|128;
  return Array.from(bytes,(v,i)=>([4,6,8,10].includes(i)?'-':'')+v.toString(16).padStart(2,'0')).join('');
}

export function Accounts({env,fund=false}) {
  const [page,setPage]=useState(0);
  const account=useData(`/api/account?fund=${fund}&offset=${page*50}`,env.revision);
  const [operation,newOperation]=useState(()=>fund?operationId():null);
  return <>
    <Panel title={fund?'Счёт гарантийного фонда':'Баланс баллов'}>
      <Result state={account}>{({account:a,entries})=><>
        <div className="stats">{[['Доступно',a.available],['Всего',a.balance],['Зарезервировано',a.reserved_balance]].map(([k,v])=>
          <div key={k}><span>{k}</span><strong>{money(v)}</strong></div>)}</div>
        <h3>Операции</h3>
        <Grid rows={entries} columns={[[ 'entry_type','Операция',v=>v==='CREDIT'?'Начисление':'Списание'],
          ['amount','Баллы',money],['description','Основание'],['chain_id','Цепочка'],rowsTime]}/>
        <Pager page={page} hasNext={entries.length===50} onChange={setPage}/>
      </>}</Result>
    </Panel>
    {fund && <Disclosure title="Перевести взнос в фонд">
      <Form fields={[number('contributorId','Номер участника',positiveId),number('amount','Сумма в баллах',{...amount,min:0.01})]}
        button="Зачислить взнос" submit={b=>post('/api/account/fund/deposits',{...b,operationId:operation})}
        after={()=>{newOperation(operationId());env.changed('Взнос зачислен');}} reset/>
    </Disclosure>}
  </>;
}
const roles=['PARTICIPANT','OPERATOR','ARBITER','ADMIN'];
export function Admin({env}) {
  const [query,setQuery]=useState('');
  const [page,setPage]=useState(0);
  const [person,setPerson]=useState(null);
  const [audit,setAudit]=useState({});
  const [auditPage,setAuditPage]=useState(0);
  const [reconciliation,setReconciliation]=useState(null);
  const people=useData('/api/admin/participants?'+new URLSearchParams({query,offset:page*50}),env.revision);
  const journal=useData('/api/admin/audit?'+new URLSearchParams({offset:auditPage*50,...Object.fromEntries(Object.entries(audit).filter(([,v])=>v))}),env.revision);
  const risks=useData('/api/admin/risk-signals',env.revision);
  return <>
    <Panel title="Участники и доступ">
      <Form fields={[field('query','Имя или электронная почта',{maxLength:120})]} button="Найти участника"
        submit={async b=>{setQuery(b.query??'');setPage(0);setPerson(null);}}/>
      {person && <div className="detail" key={person.id}><h3>{person.full_name} · №{person.id}</h3>
        <Form fields={[select('role','Роль',roles,required),select('assigned','Действие',[['true','Назначить'],['false','Отозвать']],{...required,as:'boolean'})]}
          button="Изменить роль" submit={({role,assigned})=>request(`/api/admin/participants/${person.id}/roles/${role}`,'PUT',{assigned})}
          after={()=>env.changed('Роль обновлена')}/>
        <Form fields={[select('status','Статус',['ACTIVE','BLOCKED'],required),note('reason','Причина',{required:true,maxLength:1000})]}
          button="Изменить статус" submit={b=>request(`/api/admin/participants/${person.id}/status`,'PUT',b)}
          after={()=>env.changed('Статус обновлён')}/>
      </div>}
      <Result state={people}>{rows=><>
        <Grid rows={rows} columns={[[ 'id','№'],['full_name','Имя',(_,row)=><button className="text-button" onClick={()=>setPerson(row)}>{row.full_name}</button>],
          ['email','Почта'],['roles','Роли',v=>v.split(',').filter(Boolean).map(label).join(', ')],desc('status','Статус')]}/>
        <Pager page={page} hasNext={rows.length===50} onChange={setPage}/>
      </>}</Result>
    </Panel>
    <Directories env={env}/>
    <Disclosure title="Аудит операций">
      <Form fields={[field('entityType','Тип объекта',{placeholder:'exchange_chains'}),number('entityId','Номер объекта',{min:1,step:1})]}
        button="Фильтровать журнал" submit={async b=>{setAudit(b);setAuditPage(0);}}/>
      <Result state={journal}>{rows=><>
        <Grid rows={rows} columns={[['id','Запись'],['action_code','Действие'],['entity_type','Объект'],['entity_id','№ объекта'],['result','Результат'],rowsTime]}/>
        <Pager page={auditPage} hasNext={rows.length===50} onChange={setAuditPage}/>
      </>}</Result>
    </Disclosure>
    <Disclosure title="Сигналы для проверки">
      <Result state={risks}>{rows=><Grid rows={rows} columns={[['signal','Сигнал'],['participants','Участники'],['accounts','Всего']]}/>}</Result>
    </Disclosure>
    <Disclosure title="Сверка счетов и резервов">
      <Action run={()=>post('/api/admin/reconciliation')} after={setReconciliation}>Выполнить сверку</Action>
      {reconciliation && <p role="status">{reconciliation.ok?'Сверка пройдена.':'Есть расхождения.'}
        {' '}Проводки: {reconciliation.ledgerErrors}. Резервы вещей: {reconciliation.reservationErrors}. Резервы баллов: {reconciliation.holdErrors}.</p>}
    </Disclosure>
  </>;
}

function Directories({env}) {
  const values=useData('/api/admin/directories',env.revision);
  const [category,chooseCategory]=useState(null);
  const [point,choosePoint]=useState(null);
  return <Disclosure title="Категории и пункты выдачи">
    <Result state={values}>{data=><>
      <h3>Категории</h3>
      <label className="stack">Редактирование категории
        <select value={category??''} onChange={e=>chooseCategory(Number(e.target.value)||null)}>
          <option value="">Новая категория</option>
          {data.categories.map(c=><option key={c.id} value={c.id}>{c.name}</option>)}
        </select>
      </label>
      <CategoryEditor key={category??'new'} selected={data.categories.find(c=>c.id===category)} env={env}/>
      <h3>Пункты выдачи</h3>
      <label className="stack">Редактирование пункта
        <select value={point??''} onChange={e=>choosePoint(Number(e.target.value)||null)}>
          <option value="">Новый пункт</option>
          {data.points.map(p=><option key={p.id} value={p.id}>{p.name}</option>)}
        </select>
      </label>
      <PointEditor key={point??'new'} selected={data.points.find(p=>p.id===point)} env={env}/>
    </>}</Result>
  </Disclosure>;
}
function CategoryEditor({selected:c,env}) {
  return <Form fields={[field('name','Название категории',{...required,maxLength:120,value:c?.name}),
    note('description','Описание категории',{value:c?.description}),
    field('active','Показывать в каталоге',{type:'checkbox',value:c?.is_active??true})]}
    button="Сохранить категорию" submit={b=>c ? request(`/api/admin/categories/${c.id}`,'PUT',b) : post('/api/admin/categories',b)}
    after={()=>env.changed('Категория сохранена')} reset={!c}/>;
}
function PointEditor({selected:p,env}) {
  return <Form fields={[field('name','Название пункта',{...required,maxLength:150,value:p?.name}),
    field('address','Адрес',{...required,maxLength:2000,value:p?.address}),
    field('city','Город',{...required,maxLength:120,value:p?.city}),
    number('dailyFee','Тариф хранения за сутки, баллы',{...amount,value:p?.storage_fee_per_day??0}),
    select('status','Доступность пункта',[['ACTIVE','Работает'],['INACTIVE','Неактивен'],['CLOSED','Закрыт']],{...required,value:p?.status??'ACTIVE'})]}
    button="Сохранить пункт" submit={b=>p ? request(`/api/admin/pickup-points/${p.id}`,'PUT',b) : post('/api/admin/pickup-points',b)}
    after={()=>env.changed('Пункт выдачи сохранён')} reset={!p}/>;
}
