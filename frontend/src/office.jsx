import React,{useState} from 'react';
import {Action,amount,date,desc,Disclosure,field,Form,Grid,label,money,named,note,number,Pager,Panel,Photos,pickupPointLabel,post,positiveId,request,required,Result,rowsTime,select,Status,Upload,useData,yesNo} from './ui.jsx';

const claimFields=[field('reason','Краткая причина',{...required,maxLength:200}),note('description','Подробности',{maxLength:4000})];
export function Disputes({env,focus,context}) {
  const [page,setPage]=useState(0);
  const claims=useData('/api/disputes?offset='+page*50,env.revision);
  return <>
    {(env.has('PARTICIPANT')||env.has('OPERATOR')||env.has('ADMIN')) && <details className="disclosure" open={context?.chainId ? true : undefined}>
      <summary>Открыть обращение</summary>
      <Form key={context?.transferId??context?.chainId??'new'} fields={[
        number('chainId','Номер цепочки',{...positiveId,value:context?.chainId}),
        number('transferId','Номер передачи, если известен',{min:1,step:1,value:context?.transferId}),
        select('type','Тип обращения',(env.has('OPERATOR')||env.has('ADMIN'))?['CLAIM','INCIDENT']:['CLAIM'],{...required,value:env.has('OPERATOR')&&!env.has('PARTICIPANT')?'INCIDENT':'CLAIM'}),
        ...claimFields]} button="Отправить обращение" reset
        submit={b=>post('/api/disputes',b)} after={r=>env.go('disputes',r.id,'Обращение принято')}/>
    </details>}
    {focus && <DisputeDetail id={focus} env={env}/>}
    <Panel title="Обращения">
      <Result state={claims}>{rows=><>
        <Grid rows={rows} columns={[[ 'id','Обращение',v=><button className="text-button" onClick={()=>env.go('disputes',v)}>№{v}</button>],
          desc('dispute_type','Тип'),['chain_id','Цепочка'],['reason','Причина'],desc('status','Состояние'),['opened_at','Открыто',date]]}/>
        <Pager page={page} hasNext={rows.length===50} onChange={setPage}/>
      </>}</Result>
    </Panel>
  </>;
}
function DisputeDetail({id,env}) {
  const detail=useData('/api/disputes/'+id,env.revision);
  return <Panel title={'Обращение №'+id}><Result state={detail}>{({dispute:d,votes,photos})=>{
    const appeal=d.dispute_type==='APPEAL';
    const open=['OPEN','IN_REVIEW'].includes(d.status);
    const owner=env.actor.id===d.opened_by;
    const assigned=env.actor.id===d.responsible_arbiter_id;
    return <>
      <div className="meta"><Status value={d.status}/><span>{label(d.dispute_type)}</span>
        <button className="text-button" onClick={()=>env.go('exchanges',d.chain_id)}>Цепочка №{d.chain_id}</button>
        {d.parent_dispute_id && <button className="text-button" onClick={()=>env.go('disputes',d.parent_dispute_id)}>Исходная претензия</button>}</div>
      <h3>{d.reason}</h3><p>{d.description}</p>
      {d.decision_text && <p><b>Решение.</b> {d.decision_text} {d.compensation_amount && `Компенсация ${d.compensation_amount} баллов.`}</p>}
      <Photos files={photos}/>
      {open && (owner||assigned||env.has('ADMIN')) && <Upload path={`/api/disputes/${id}/photos`} after={()=>env.changed('Доказательство добавлено')}/>}
      {open && !appeal && env.has('ADMIN') && <Disclosure title="Назначить арбитра">
        <Form fields={[number('arbiterId','Номер арбитра',positiveId)]} button="Назначить"
          submit={b=>post(`/api/disputes/${id}/assign`,b)} after={()=>env.changed('Арбитр назначен')}/>
      </Disclosure>}
      {open && !appeal && env.has('ARBITER') && !d.responsible_arbiter_id &&
        <Action run={()=>post(`/api/disputes/${id}/assign`)} after={()=>env.changed('Обращение принято в работу')}>Взять в работу</Action>}
      {open && !appeal && assigned && env.has('ARBITER') && <Disclosure title="Вынести решение">
        <Form fields={[select('outcome','Решение',['CONTINUE','RETURN','COMPENSATE','DISMISS'],required),
          note('explanation','Обоснование',{required:true,maxLength:4000}),number('compensation','Баллы компенсации',{min:0.01,step:0.01})]}
          button="Записать решение" submit={b=>post(`/api/disputes/${id}/resolve`,b)}
          after={()=>env.changed('Решение записано')}/>
      </Disclosure>}
      {!open && !appeal && env.has('PARTICIPANT') && d.status==='RESOLVED' && <Disclosure title="Подать апелляцию">
        <Form fields={claimFields} button="Подать апелляцию" submit={b=>post(`/api/disputes/${id}/appeal`,b)}
          after={r=>env.go('disputes',r.id,'Апелляция зарегистрирована')}/>
      </Disclosure>}
      {appeal && <Grid rows={votes} columns={[['arbiter_id','Арбитр'],['decision','Голос'],['comment','Обоснование'],['voted_at','Дата',date]]}/>}
      {open && appeal && env.has('ARBITER') && !votes.some(v=>v.arbiter_id===env.actor.id) && <Disclosure title="Голосование по апелляции">
        <Form fields={[select('decision','Голос',['UPHOLD','REVERSE','PARTIAL'],required),note('note','Комментарий')]}
          button="Отправить голос" submit={b=>post(`/api/disputes/${id}/votes`,b)} after={()=>env.changed('Голос учтён')}/>
      </Disclosure>}
      {!open && !appeal && env.has('ADMIN') && d.status==='RESOLVED' &&
        <Action run={()=>post(`/api/disputes/${id}/settle`)} after={()=>env.changed('Исполнение решения зафиксировано')}>Исполнить решение</Action>}
    </>;
  }}</Result></Panel>;
}

export function Profile({env}) {
  const profile=useData('/api/profile',env.revision);
  return <Panel title="Личные данные"><Result state={profile}>{({profile:p,history,roles})=><>
    <p>{p.email} · {roles.map(label).join(', ')}</p>
    <ProfileEditor profile={p} env={env}/>
    <h3>Изменения профиля</h3><Grid rows={history} columns={[['action_code','Действие'],rowsTime]}/>
  </>}</Result></Panel>;
}

function ProfileEditor({profile:p,env}) {
  const [query,setQuery]=useState('');
  const [selected,setSelected]=useState(p.default_pickup_point_id??'');
  const search=query.trim().toLocaleLowerCase('ru');
  const points=env.points.filter(point=>String(point.id)===String(selected)||pickupPointLabel(point).toLocaleLowerCase('ru').includes(search));
  return <>
    <label className="stack">Поиск пункта по городу или адресу
      <input type="search" value={query} onChange={e=>setQuery(e.target.value)} placeholder="Название, город или улица"/>
    </label>
    {search&&!points.some(point=>pickupPointLabel(point).toLocaleLowerCase('ru').includes(search))&&<p className="muted">По этому запросу нет доступных пунктов выдачи.</p>}
    <Form fields={[field('fullName','Имя',{required:true,value:p.full_name,maxLength:200}),
      field('phone','Телефон',{value:p.phone,maxLength:30}),
      select('pickupPointId','Пункт выдачи по умолчанию',points.map(point=>[point.id,pickupPointLabel(point)]),
        {as:'number',value:selected,onChange:event=>setSelected(event.target.value)})]}
      button="Сохранить профиль" submit={b=>request('/api/profile','PATCH',b)} after={()=>env.changed('Профиль обновлён')}>
      <p className="muted">Выбранный пункт применяется к будущим обменам. Пункты уже согласованных передач сохраняются.</p>
    </Form>
  </>;
}

export function Accounts({env,fund=false}) {
  const [page,setPage]=useState(0);
  const account=useData(`/api/account?fund=${fund}&offset=${page*50}`,env.revision);
  const [operation,newOperation]=useState(()=>crypto.randomUUID());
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
        after={()=>{newOperation(crypto.randomUUID());env.changed('Взнос зачислен');}} reset/>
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
