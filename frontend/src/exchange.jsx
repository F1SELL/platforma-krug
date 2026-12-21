import React, {useState} from 'react';
import {Action,date,desc,Disclosure,field,Form,Grid,label,named,note,number,Pager,Panel,Photos,post,positiveId,required,Result,rowsTime,select,Status,Upload,useData,yesNo,conditions} from './ui.jsx';

const exchangeColumns=[['id','Цепочка'],desc('status','Состояние'),['links','Вещей'],desc('my_decision','Моё решение'),
  ['confirmation_deadline','Срок согласия',date]];
export function Exchanges({env,focus}) {
  const [page,setPage]=useState(0);
  const list=useData('/api/exchanges?offset='+page*50,env.revision);
  return <>
    {focus && <ExchangeDetail key={focus} id={focus} env={env}/>}
    <Panel title="Предложения и история">
      <Result state={list}>{rows=><>
        <Grid rows={rows} columns={[...exchangeColumns,['open','Карточка',(_,r)=><button className="text-button" onClick={()=>env.go('exchanges',r.id)}>Открыть №{r.id}</button>]]}/>
        <Pager page={page} onChange={setPage} hasNext={rows.length===50}/>
      </>}</Result>
      {env.has('ADMIN') && <Disclosure title="Проверить просроченные предложения">
        <Form fields={[number('limit','Размер пакета',{...positiveId,max:1000,value:100})]} button="Обработать просроченные"
          submit={b=>post('/api/exchanges/expire?limit='+b.limit)}
          after={r=>env.changed(`Истёкших предложений обработано: ${r.length}`)}/>
      </Disclosure>}
    </Panel>
  </>;
}
function cycleOrder(links) {
  if (!links.length) return [];
  const byOffer=new Map(links.map(l=>[l.offered_item_id,l]));
  const result=[];
  let current=links[0];
  const seen=new Set();
  while (current && !seen.has(current.offered_item_id)) {
    seen.add(current.offered_item_id);
    result.push(current);
    current=byOffer.get(current.desired_item_id);
  }
  return result.length===links.length ? result:links;
}
function ExchangeDetail({id,env}) {
  const detail=useData('/api/exchanges/'+id,env.revision);
  return <Panel title={'Цепочка №'+id}><Result state={detail}>{({chain,links,participants,transfers,history,reservations})=>{
    const active=['CONFIRMED','IN_PROGRESS'].includes(chain.status);
    const mine=participants.find(p=>p.participant_id===env.actor.id);
    return <>
      <div className="meta"><Status value={chain.status}/> {chain.cancel_reason && <span>{chain.cancel_reason}</span>}
        {chain.confirmation_deadline && <span>Срок согласия {date(chain.confirmation_deadline)}</span>}</div>
      <h3>Что участники отдают и получают</h3>
      <div className="cycle">{cycleOrder(links).map(l=><div key={l.offered_item_id}><b>{l.offered_title}</b><span aria-hidden="true">→</span>
        <small>получает {l.desired_title}</small></div>)}{links.length>1 && <span aria-label="Замыкается">↻</span>}</div>
      <p className="muted">{reservations.length} вещей в резерве</p>
      <Grid rows={participants} columns={[['participant_id','Участник'],desc('decision_status','Решение'),['decision_at','Когда',date]]}/>
      {chain.status==='AWAITING_CONFIRMATION' && mine?.decision_status==='PENDING' && <div className="row">
        <Action run={()=>post(`/api/exchanges/${id}/decision`,{accepted:true})} after={()=>env.changed('Согласие записано')}>Согласиться</Action>
        <Action run={()=>post(`/api/exchanges/${id}/decision`,{accepted:false})} after={()=>env.changed('Отказ записан')}>Отказаться</Action>
      </div>}
      <h3>Передачи вещей</h3>
      <Grid rows={transfers} columns={[[ 'id','Передача',v=><button className="text-button" onClick={()=>env.go('transfers',v)}>№{v}</button>],
        ['item_id','Вещь'],['sender_id','Отправитель'],['recipient_id','Получатель'],desc('delivery_status','Доставка'),desc('final_outcome','Итог')]}/>
      {env.has('ADMIN') && chain.status==='IN_PROGRESS' && <Action run={()=>post(`/api/exchanges/${id}/complete`)}
        after={()=>env.changed('Цепочка закрыта')}>Закрыть обмен</Action>}
      {env.has('ADMIN') && (active||chain.status==='AWAITING_CONFIRMATION') && !chain.cancel_reason && <Disclosure title="Отменить обмен">
        <Form fields={[note('reason','Причина отмены',{required:true,maxLength:1000})]} button="Начать отмену"
          submit={b=>post(`/api/exchanges/${id}/cancel`,b)}
          after={r=>env.changed(r.completed?'Обмен отменён, резервы сняты':'Оформите возвраты принятых вещей')}/>
      </Disclosure>}
      {mine && (active||chain.status==='COMPLETED') && <button className="secondary" onClick={()=>env.go('disputes',null,null,{chainId:id})}>Подать претензию</button>}
      <Disclosure title="История обмена"><Grid rows={history} columns={[['action_code','Действие'],['result','Результат'],rowsTime]}/></Disclosure>
    </>;
  }}</Result></Panel>;
}

export function Transfers({env,focus}) {
  const [page,setPage]=useState(0);
  const [filter,setFilter]=useState({});
  const q = new URLSearchParams({offset:page*50,...Object.fromEntries(Object.entries(filter).filter(([,v])=>v))});
  const list=useData('/api/transfers?'+q,env.revision);
  return <>
    {focus && <TransferDetail key={focus} id={focus} env={env}/>}
    <Panel title="Очередь передач">
      <Form fields={[select('pointId','Пункт выдачи',named(env.points)),select('status','Состояние',
        ['NOT_STARTED','IN_TRANSIT','READY_FOR_PICKUP','RECEIVED','FAILED'])]} button="Применить фильтр"
        submit={async b=>{setFilter(b);setPage(0);}}/>
      <Result state={list}>{rows=><>
        <Grid rows={rows} columns={[[ 'id','Передача',v=><button className="text-button" onClick={()=>env.go('transfers',v)}>№{v}</button>],
          ['title','Вещь'],['source_pickup_point_id','Откуда',env.point],['destination_pickup_point_id','Куда',env.point],desc('delivery_status','Доставка'),
          ['intake_accepted','Приёмка',v=>v?'Принято':'Ожидает']]}/>
        <Pager page={page} onChange={setPage} hasNext={rows.length===50}/>
      </>}</Result>
    </Panel>
  </>;
}
function TransferDetail({id,env}) {
  const detail=useData('/api/transfers/'+id,env.revision);
  const [pickup,setPickup]=useState(null);
  return <Panel title={'Передача №'+id}><Result state={detail}>{({transfer:t,acts,photos})=>{
    const receiver=t.recipient_id===env.actor.id;
    const operator=env.has('OPERATOR');
    return <>
      <div className="meta"><Status value={t.delivery_status}/>
        <span>{env.point(t.source_pickup_point_id)} → {env.point(t.destination_pickup_point_id)}</span>
        <button className="text-button" onClick={()=>env.go('exchanges',t.chain_id)}>Цепочка №{t.chain_id}</button></div>
      <h3>Акты осмотра</h3>
      <Grid rows={acts} columns={[desc('outcome','Решение'),['observed_condition','Состояние'],['note','Замечание'],['inspected_at','Когда',date]]}/>
      <Photos files={photos}/>
      {operator && <Upload path={`/api/transfers/${id}/photos`} after={()=>env.changed('Фотография передачи добавлена')}/>}
      {operator && t.return_required && <Disclosure title="Вернуть вещь отправителю">
        <Form fields={[note('note','Сведения о возврате',required)]} button="Записать возврат"
          submit={b=>post(`/api/transfers/${id}/return`,b)} after={()=>env.changed('Возврат записан')}/>
      </Disclosure>}
      {operator && t.delivery_status==='NOT_STARTED' && <Disclosure title="Оформить приёмку">
        <Form fields={[select('condition','Фактическое состояние',conditions,required),
          select('accepted','Принять вещь',yesNo,{...required,as:'boolean'}),note('note','Замечание или причина отказа')]}
          button="Записать акт" submit={b=>post(`/api/transfers/${id}/intake`,b)} after={()=>env.changed('Акт записан')}/>
      </Disclosure>}
      {receiver && t.delivery_status==='READY_FOR_PICKUP' && <>
        <Action run={()=>post(`/api/transfers/${id}/code`)} after={setPickup}>Получить код выдачи</Action>
        {pickup && <p className="code" role="status"><strong>{pickup.code}</strong> до {date(pickup.expiresAt)}</p>}
      </>}
      {operator && t.delivery_status==='READY_FOR_PICKUP' && <Disclosure title="Выдать или оформить отказ">
        <Form fields={[field('code','Восьмизначный код',{...required,pattern:'[0-9]{8}'}),
          select('accepted','Получатель принимает вещь',yesNo,{...required,as:'boolean'}),note('reason','Причина отказа')]}
          button="Подтвердить выдачу" submit={b=>post(`/api/transfers/${id}/handover`,b)}
          after={r=>r.disputeId ? env.go('disputes',r.disputeId,'Отказ оформлен, претензия открыта') : env.changed(r.message ?? 'Вещь выдана')}/>
      </Disclosure>}
      {(receiver||t.sender_id===env.actor.id) && <button className="secondary"
        onClick={()=>env.go('disputes',null,null,{chainId:t.chain_id,transferId:id})}>Претензия по передаче</button>}
      {receiver && Number(t.storage_fee_due)>0 && <Action run={()=>post(`/api/transfers/${id}/storage-payment`)}
        after={()=>env.changed('Хранение оплачено')}>Оплатить хранение ({t.storage_fee_due} баллов)</Action>}
    </>;
  }}</Result></Panel>;
}

export function Shipments({env,focus}) {
  const [page,setPage]=useState(0);
  const list=useData('/api/shipments?offset='+page*50,env.revision);
  return <>
    <Disclosure title="Сформировать рейс">
      <Form fields={[select('origin','Пункт отправления',named(env.points),{...required,as:'number'}),
        select('destination','Пункт назначения',named(env.points),{...required,as:'number'}),
        field('plannedAt','Запланированное время',{type:'datetime-local'}),
        field('transferIds','Номера принятых передач через запятую',{...required,as:'ids',placeholder:'2001, 2002'})]}
        button="Создать рейс" submit={b=>post('/api/shipments',b)}
        after={r=>env.go('shipments',r.id,'Рейс создан')}/>
    </Disclosure>
    <Panel title="Рейсы">
      <Result state={list}>{rows=>{
        const route=rows.find(r=>r.id===focus);
        const next={PLANNED:['IN_TRANSIT','CANCELLED'],IN_TRANSIT:['ARRIVED','INCIDENT']};
        return <>
          {route && <div className="detail"><h3>Рейс №{route.id}</h3>
            <p>{route.source} → {route.destination} <Status value={route.status}/></p>
            {next[route.status] && <Form fields={[select('status','Новое состояние',next[route.status],required),note('reason','Описание сбоя')]}
              button="Обновить рейс" submit={b=>post(`/api/shipments/${route.id}/status`,b)} after={()=>env.changed('Рейс обновлён')}/>}
            {route.incident_description && <p>{route.incident_description}</p>}
          </div>}
          <Grid rows={rows} columns={[[ 'id','Рейс',v=><button className="text-button" onClick={()=>env.go('shipments',v)}>№{v}</button>],
            ['source','Отправление'],['destination','Назначение'],['transfer_count','Передач'],desc('status','Состояние'),['planned_at','Плановое время',date]]}/>
          <Pager page={page} onChange={setPage} hasNext={rows.length===50}/>
        </>;
      }}</Result>
    </Panel>
  </>;
}
