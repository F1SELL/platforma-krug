import React, {useState} from 'react';
import {ArrowDown,ChevronDown,ImageOff,Repeat2} from 'lucide-react';
import {Action,appPath,date,desc,Disclosure,field,Form,Grid,label,money,note,number,Pager,Panel,Photos,pickupPointLabel,post,positiveId,required,Result,rowsTime,select,Status,Upload,useData,conditions} from './ui.jsx';
import './exchange.css';

const sections=[['new','Новые предложения'],['pending','Ждут моего ответа'],['active','В исполнении'],['history','История']];
const emptyExchanges={new:'Когда найдётся подходящий обмен, здесь появится предложение.',
  pending:'Сейчас нет предложений, на которые вам нужно ответить.',active:'Здесь появятся обмены, на которые согласились все участники.',
  history:'Здесь будут завершённые и отменённые обмены.'};
const isActive=chain=>['CONFIRMED','IN_PROGRESS'].includes(chain.status);
const isExpired=chain=>chain.expired || (chain.status==='AWAITING_CONFIRMATION' && chain.confirmation_deadline && Date.parse(chain.confirmation_deadline)<=Date.now());
const isAwaiting=chain=>chain.status==='AWAITING_CONFIRMATION' && !isExpired(chain);
const exchangeStatus=chain=>isExpired(chain)?'OFFER_EXPIRED':chain.cancel_reason && isActive(chain)?'CANCELLING':chain.status;
const actionLabels={EXCHANGE_PROPOSED:'Предложение создано',EXCHANGE_DECISION:'Участник ответил',EXCHANGE_CONFIRMED:'Все участники согласились',
  EXCHANGE_CANCELLED:'Предложение отменено',EXCHANGE_COMPLETED:'Обмен завершён',CANCELLATION_REQUEST:'Начата отмена',
  CANCELLATION_COMPLETED:'Отмена завершена',CLOSURE_REQUEST:'Обмен закрыт'};

function itemLink(itemId,title,env) {
  return <a href={'#catalog/'+itemId} onClick={e=>{e.preventDefault();env.go('catalog',itemId,null,{returnTo:env.returnTo});}}>{title||'Вещь'}</a>;
}
function ItemPhoto({photoId}) {
  const [unavailable,setUnavailable]=useState(false);
  return <span className="exchange-photo">
    {photoId&&!unavailable?<img src={appPath('/api/photos/'+photoId)} alt="" onError={()=>setUnavailable(true)} loading="lazy"
      onLoad={event=>{const img=event.currentTarget;if(img.naturalWidth<=1||img.naturalHeight<=1)setUnavailable(true);}}/>:
      <ImageOff size={25} aria-label="Нет фотографии"/>}
  </span>;
}
function ItemSide({title,link,side,env}) {
  const itemId=link[side+'_item_id'];
  return <div className="exchange-side"><h3>{title}</h3>
    <a className="exchange-item" href={'#catalog/'+itemId} onClick={e=>{e.preventDefault();env.go('catalog',itemId,null,{returnTo:env.returnTo});}}>
      <ItemPhoto key={itemId} photoId={link[side+'_photo_id']}/>
      <div className="exchange-item-text"><strong>{link[side+'_title']}</strong>
        <span className="muted">{label(link[side+'_condition'])??'Состояние не указано'}</span>
        <span className="item-price">{money(link[side+'_value'])} <small>баллов</small></span>
      </div>
    </a>
  </div>;
}
function SectionLinks({choices,current,onChange,page}) {
  return <nav className="section-links" aria-label={page==='exchanges'?'Разделы обменов':'Разделы передач'}>
    {choices.map(([value,title])=><a key={value} href={'#'+page+'/'+value} aria-current={current===value?'page':undefined}
      onClick={e=>{e.preventDefault();onChange(value);}}>{title}</a>)}
  </nav>;
}
export function Exchanges({env,focus,context}) {
  const section=context?.section??'new';
  return <>
    <SectionLinks page="exchanges" choices={sections} current={focus?null:section} onChange={value=>env.go('exchanges',null,null,{section:value})}/>
    {focus?<ExchangeDetail key={focus} id={focus} env={{...env,returnTo:{page:'exchanges',focus}}}/>:<ExchangeList key={section} section={section} env={env}/>}
  </>;
}
function ExchangeList({env,section}) {
  const [page,setPage]=useState(0);
  const list=useData(`/api/exchanges?section=${section}&offset=${page*50}`,env.exchangeRevision);
  return <Panel title={sections.find(([key])=>key===section)?.[1]??'Обмены'}>
    <Result state={list}>{rows=>{
      const visible=['new','pending'].includes(section)?rows.filter(isAwaiting):rows;
      return <>
      {!visible.length?<p className="muted">{emptyExchanges[section]}</p>:<div className="exchange-list">
        {visible.map(r=><article className="exchange-list-row" key={r.id}>
          <div className="exchange-summary">
            {r.offered_title && r.desired_title?<><div><span>Вы отдаёте</span><strong>{r.offered_title}</strong></div>
              <div><span>Вы получаете</span><strong>{r.desired_title}</strong></div></>:<strong>Обмен из {r.links} вещей</strong>}
          </div>
          <div className="exchange-list-status"><Status value={exchangeStatus(r)}/>
            {isAwaiting(r)&&<><span>{r.accepted_count} из {r.links} согласились</span><span>Ответ до {date(r.confirmation_deadline)}</span>
              {r.my_decision==='PENDING'&&<b>Нужен ваш ответ</b>}
              {r.my_decision==='ACCEPTED'&&<span>Вы приняли обмен</span>}</>}
          </div>
          <button className="secondary" onClick={()=>env.go('exchanges',r.id)}>Открыть обмен{!r.offered_title?` №${r.id}`:''}</button>
        </article>)}
      </div>}
      <Pager page={page} onChange={setPage} hasNext={rows.length===50}/>
    </>;}}</Result>
    {env.has('ADMIN') && <Disclosure title="Проверить просроченные предложения">
      <Form fields={[number('limit','Размер пакета',{...positiveId,max:1000,value:100})]} button="Обработать просроченные"
        submit={b=>post('/api/exchanges/expire?limit='+b.limit)} after={r=>env.changed(`Истёкших предложений обработано: ${r.length}`)}/>
    </Disclosure>}
  </Panel>;
}
function cycleOrder(links,actorId) {
  if (!links.length) return [];
  const byOffer=new Map(links.map(l=>[l.offered_item_id,l]));
  const result=[];
  let current=links.find(l=>l.offered_owner_id===actorId)??links[0];
  const seen=new Set();
  while (current && !seen.has(current.offered_item_id)) {
    seen.add(current.offered_item_id);
    result.push(current);
    current=byOffer.get(current.desired_item_id);
  }
  return result.length===links.length ? result:links;
}
function decisionLabel(p) {
  return {ACCEPTED:'Согласие получено',REJECTED:'Отказ',PENDING:'Ждём ответ',EXPIRED:'Срок ответа истёк'}[p.decision_status];
}
function cancellationText(chain,participants) {
  if (isExpired(chain) || participants.some(p=>p.decision_status==='EXPIRED')) return 'Срок ответа истёк. Обмен не состоялся.';
  if (participants.some(p=>p.decision_status==='REJECTED')) return 'Один из участников отказался от обмена.';
  if (chain.status==='CANCELLED') return 'Обмен отменён.';
  if (chain.cancel_reason) return 'Обмен отменяется. Принятые вещи нужно вернуть.';
  return null;
}
function DecisionActions({id,env,disabled,canAccept}) {
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  async function answer(accepted) {
    setBusy(true);setError('');
    try {
      const result=await post(`/api/exchanges/${id}/decision`,{accepted});
      env.changed(result.status==='CANCELLED'?'Обмен отменён':accepted?'Согласие записано':'Отказ записан');
    } catch (e) {setError(e.message);}
    finally {setBusy(false);}
  }
  return <>
    <div className="row exchange-actions">
      <button disabled={busy||disabled||!canAccept} onClick={()=>answer(true)}>Принять обмен</button>
      <button className="secondary" disabled={busy||disabled} onClick={()=>answer(false)}>Отказаться</button>
    </div>
    {error && <p className="alert" role="alert">{error}</p>}
  </>;
}
function ExchangeDetail({id,env}) {
  const detail=useData('/api/exchanges/'+id,env.exchangeRevision);
  return <Panel title="Условия обмена"><Result state={detail}>{({chain,links,participants,transfers,history})=>{
    const active=isActive(chain);
    const awaiting=isAwaiting(chain);
    const mine=participants.find(p=>p.participant_id===env.actor.id);
    const myLink=links.find(l=>l.offered_owner_id===env.actor.id);
    const accepted=participants.filter(p=>p.decision_status==='ACCEPTED').length;
    const ordered=cycleOrder(links,env.actor.id);
    const who=id=>id===env.actor.id?'Вы':participants.find(p=>p.participant_id===id)?.display_name??'Участник';
    const allDelivered=transfers.length===links.length&&transfers.length>0&&transfers.every(t=>t.delivery_status==='RECEIVED');
    const canComplete=chain.status==='IN_PROGRESS'&&!chain.cancel_reason&&!chain.has_open_disputes&&allDelivered&&
      transfers.every(t=>t.final_outcome==='COMPLETED'&&!t.return_required&&Number(t.storage_fee_due)===0);
    const canCancel=awaiting||(active&&!allDelivered&&!chain.cancel_reason&&!chain.has_open_disputes&&!transfers.some(t=>t.delivery_status==='IN_TRANSIT'));
    const claimDeadline=chain.claim_deadline??(chain.completed_at?new Date(Date.parse(chain.completed_at)+86400000):null);
    const canClaim=!chain.cancel_reason&&(active||chain.status==='COMPLETED')&&(!claimDeadline||Date.parse(claimDeadline)>=Date.now());
    return <>
      <div className="meta"><Status value={exchangeStatus(chain)}/>
        {awaiting && <span>Ответ до {date(chain.confirmation_deadline)}</span>}
        {chain.status==='COMPLETED'&&chain.completed_at&&<span>Завершён {date(chain.completed_at)}</span>}
      </div>
      {cancellationText(chain,participants)&&<p className="muted">{cancellationText(chain,participants)}</p>}
      {myLink&&<div className="exchange-pair">
        <ItemSide title="Вы отдаёте" link={myLink} side="offered" env={env}/>
        <ItemSide title="Вы получаете" link={myLink} side="desired" env={env}/>
      </div>}
      {awaiting && <div className="exchange-progress">
        <div className="meta"><strong>Согласились {accepted} из {participants.length}</strong><span>Осталось ответить {participants.length-accepted}</span></div>
        <progress value={accepted} max={participants.length||1} aria-label="Согласия участников"/>
        {mine?.decision_status==='ACCEPTED'&&<p className="muted">Вы приняли обмен. Ждём остальных участников.</p>}
        {env.has('PARTICIPANT')&&mine?.decision_status==='PENDING'&&<>
          <div className="confirmation-point">
            <strong>Ваш пункт сдачи и получения</strong>
            {env.pickupReady&&env.pickupPoint?<p>{pickupPointLabel(env.pickupPoint)}</p>:
              <p>{env.pickupReady?'Выберите действующий пункт выдачи, чтобы принять обмен.':'Пункт выдачи пока не проверен.'}</p>}
            <a href="#profile" onClick={e=>{e.preventDefault();env.go('profile',null,null,{returnTo:{page:'exchanges',focus:id}});}}>
              {env.pickupPoint?'Изменить пункт выдачи':'Выбрать пункт выдачи'}</a>
          </div>
          <DecisionActions id={id} env={env} disabled={detail.refreshing} canAccept={env.pickupReady&&Boolean(env.pickupPoint)}/>
        </>}
      </div>}
      <h3>Что участники отдают и получают</h3>
      <p className="muted">Каждый получает вещь следующего участника. Последний получает вещь первого.</p>
      <div className="exchange-cycle">{ordered.map((l,i)=>{
        const participant=participants.find(p=>p.participant_id===l.offered_owner_id);
        return <React.Fragment key={l.offered_item_id}>
          {i>0&&<ArrowDown className="cycle-next" size={19} aria-hidden="true"/>}
          <div className="exchange-cycle-row"><div><strong>{who(l.offered_owner_id)}</strong>
            {awaiting&&participant&&<small>{decisionLabel(participant)}</small>}</div>
            <div><small>Отдаёт</small>{itemLink(l.offered_item_id,l.offered_title,env)}</div>
            <div><small>Получает</small>{itemLink(l.desired_item_id,l.desired_title,env)}</div>
          </div>
        </React.Fragment>;
      })}{ordered.length>1&&<p className="cycle-close"><Repeat2 size={18} aria-hidden="true"/>Цикл замкнут. {who(ordered[0].offered_owner_id)} {ordered[0].offered_owner_id===env.actor.id?'отдаёте':'отдаёт'} вещь последнему участнику.</p>}</div>
      {transfers.length>0 && <><h3>Передачи вещей</h3>
        <Grid rows={transfers} columns={[[ 'id','Передача',v=><button className="text-button" onClick={()=>env.go('transfers',v)}>Подробнее</button>],
          ['item_id','Вещь',(v,t)=>itemLink(v,t.title??links.find(l=>l.offered_item_id===v)?.offered_title,env)],
          ['sender_id','Отправитель',who],['recipient_id','Получатель',who],['delivery_status','Доставка',(_,t)=><Status value={transferStatus(t)}/>]]}/>
      </>}
      {env.has('ADMIN')&&canComplete&&<Action run={()=>post(`/api/exchanges/${id}/complete`)} after={()=>env.changed('Цепочка закрыта')}>Закрыть обмен</Action>}
      {env.has('ADMIN')&&canCancel&&<Disclosure title="Отменить обмен">
        <Form fields={[note('reason','Причина отмены',{required:true,maxLength:1000})]} button="Начать отмену" submit={b=>post(`/api/exchanges/${id}/cancel`,b)}
          after={r=>env.changed(r.completed?'Обмен отменён, резервы сняты':'Оформите возвраты принятых вещей')}/>
      </Disclosure>}
      {canClaim&&((mine&&env.has('PARTICIPANT'))||env.has('OPERATOR')||env.has('ADMIN'))&&<button className="secondary" onClick={()=>env.go('disputes',null,null,{chainId:id})}>Подать претензию</button>}
      {env.has('ADMIN')&&<Disclosure title="История обмена">
        {chain.cancel_reason&&<p>Причина отмены: {chain.cancel_reason}</p>}
        <Grid rows={history} columns={[['action_code','Действие',v=>actionLabels[v]??'Изменение обмена'],rowsTime]}/>
      </Disclosure>}
    </>;
  }}</Result></Panel>;
}

const transferStatus=t=>t.return_required?'RETURN_REQUIRED':t.final_outcome==='RETURNED'?'RETURNED':t.final_outcome==='CANCELLED'?'CANCELLED':
  t.final_outcome==='COMPENSATED'?'COMPENSATED':t.delivery_status==='NOT_STARTED'&&t.intake_accepted?'INTAKE_ACCEPTED':t.delivery_status;
function transferTask(t,actorId) {
  const sender=t.sender_id===actorId, receiver=t.recipient_id===actorId;
  if (t.return_required) return sender?'Заберите вещь в пункте сдачи':'Оформляется возврат отправителю';
  if (t.final_outcome||t.delivery_status==='RECEIVED') return null;
  if (sender&&t.can_intake) return 'Принесите вещь в пункт сдачи';
  if (t.chain_has_open_disputes&&t.delivery_status==='NOT_STARTED') return t.intake_accepted?
    'Отправление приостановлено до решения претензии':'Приёмка приостановлена до решения претензии';
  if (receiver&&t.can_pickup) return 'Получите код выдачи и заберите вещь';
  if (receiver&&t.delivery_status==='READY_FOR_PICKUP') return t.chain_has_open_disputes?'Выдача приостановлена до решения претензии':'Дождитесь готовности всех вещей обмена';
  if (t.delivery_status==='FAILED') return 'Уточните состояние передачи в пункте выдачи';
  return receiver?'Дождитесь готовности к выдаче':'Вещь передана в службу доставки';
}
function transferPlace(t,actorId,env) {
  return t.sender_id===actorId?t.source_label??env.point(t.source_pickup_point_id):t.destination_label??env.point(t.destination_pickup_point_id);
}
function collectionDeadlineText(t) {
  return t.collection_deadline?`Сдать до ${date(t.collection_deadline)}`:'Срок сдачи не установлен';
}
const claimableStatus=t=>!t.chain_cancelling&&['CONFIRMED','IN_PROGRESS','COMPLETED'].includes(t.chain_status);
const claimDeadlineExpired=t=>Boolean(t.claim_deadline)&&Date.parse(t.claim_deadline)<Date.now();
function claimDeadlineText(t) {
  if (!t.claim_deadline) return t.chain_status==='COMPLETED'?'Срок подачи претензии не установлен':
    'Претензию можно подать во время обмена и в течение 24 часов после его завершения';
  return claimDeadlineExpired(t)?`Срок подачи претензии истёк ${date(t.claim_deadline)}`:`Подать претензию можно до ${date(t.claim_deadline)}`;
}
export function Transfers({env,focus,context}) {
  const staff=env.has('OPERATOR')||env.has('ADMIN');
  const participant=env.has('PARTICIPANT');
  const mine=!staff||(participant&&context?.section==='mine');
  return <>
    {staff&&participant&&<SectionLinks page="transfers" choices={[[ 'mine','Мои передачи'],['queue','Общая очередь']]} current={focus?null:mine?'mine':'queue'}
      onChange={value=>env.go('transfers',null,null,{section:value})}/>}
    {focus?<TransferDetail key={focus} id={focus} env={{...env,returnTo:{page:'transfers',focus}}}/>:
      <TransferList key={mine?'mine':'queue'} mine={mine} env={{...env,returnTo:{page:'transfers',section:mine?'mine':'queue'}}}/>}
  </>;
}
function TransferList({env,mine}) {
  const [page,setPage]=useState(0);
  const [filter,setFilter]=useState({});
  const q = new URLSearchParams({offset:page*50,mine,...Object.fromEntries(Object.entries(filter).filter(([,v])=>v))});
  const list=useData('/api/transfers?'+q,env.exchangeRevision);
  return <Panel title={mine?'Мои передачи':'Очередь передач'}>
    {!mine&&<Form fields={[select('pointId','Пункт выдачи',env.points.map(p=>[p.id,pickupPointLabel(p)])),select('status','Состояние',
      ['NOT_STARTED','IN_TRANSIT','READY_FOR_PICKUP','RECEIVED','FAILED'])]} button="Применить фильтр"
      submit={async b=>{setFilter(b);setPage(0);}}/>}
    <Result state={list}>{rows=><>
      {mine?<div className="exchange-list">{!rows.length?<p className="muted">После подтверждения обмена всеми участниками здесь появятся вещи для сдачи и получения, назначенные пункты и сроки.</p>:
        rows.map(t=><article className="transfer-list-row" key={t.id}>
          <ItemPhoto photoId={t.photo_id}/><div className="transfer-summary">
            <span className="muted">{t.sender_id===env.actor.id?'Вы отдаёте':'Вы получаете'}</span>
            <strong>{itemLink(t.item_id,t.title,env)}</strong>
            <span>{transferPlace(t,env.actor.id,env)}</span>
            {t.sender_id===env.actor.id&&t.delivery_status==='NOT_STARTED'&&!t.intake_accepted&&<span>{collectionDeadlineText(t)}</span>}
            {claimableStatus(t)&&<span>{claimDeadlineText(t)}</span>}
          </div><div className="exchange-list-status"><Status value={transferStatus(t)}/>{transferTask(t,env.actor.id)&&<b>{transferTask(t,env.actor.id)}</b>}</div>
          <button className="secondary" onClick={()=>env.go('transfers',t.id)}>Подробнее</button>
        </article>)}</div>:<Grid rows={rows} columns={[[ 'id','Передача',v=><button className="text-button" onClick={()=>env.go('transfers',v)}>№{v}</button>],
        ['title','Вещь',(v,t)=>itemLink(t.item_id,v,env)],['source_label','Откуда',(v,t)=>v??env.point(t.source_pickup_point_id)],
        ['destination_label','Куда',(v,t)=>v??env.point(t.destination_pickup_point_id)],['delivery_status','Доставка',(_,t)=><Status value={transferStatus(t)}/>]]}/>}
      <Pager page={page} onChange={setPage} hasNext={rows.length===50}/>
    </>}</Result>
  </Panel>;
}
function TransferDetail({id,env}) {
  const detail=useData('/api/transfers/'+id,env.exchangeRevision);
  const [pickup,setPickup]=useState(null);
  return <Panel title="Передача вещи"><Result state={detail}>{({transfer:t,acts,photos})=>{
    const receiver=t.recipient_id===env.actor.id;
    const sender=t.sender_id===env.actor.id;
    const operator=env.has('OPERATOR');
    const canIntake=operator&&t.can_intake;
    const canReturn=operator&&t.return_required&&t.delivery_status!=='IN_TRANSIT';
    const claimRole=(env.has('PARTICIPANT')&&(receiver||sender))||operator||env.has('ADMIN');
    const showClaimDeadline=claimRole&&claimableStatus(t);
    const canClaim=showClaimDeadline&&!claimDeadlineExpired(t);
    return <>
      <div className="meta"><Status value={transferStatus(t)}/>
        <button className="text-button" onClick={()=>env.go('exchanges',t.chain_id)}>Условия обмена</button></div>
      <div className="transfer-detail-item"><ItemPhoto photoId={t.photo_id}/><div>
        {(sender||receiver)&&<span className="muted">{sender?'Вы отдаёте':'Вы получаете'}</span>}
        <h3>{itemLink(t.item_id,t.title,env)}</h3>
        {(sender||receiver)&&transferTask(t,env.actor.id)&&<p>{transferTask(t,env.actor.id)}</p>}
      </div></div>
      <div className="transfer-route">
        <div><small>Пункт сдачи</small><strong>{t.source_label??env.point(t.source_pickup_point_id)}</strong>
          {t.delivery_status==='NOT_STARTED'&&!t.intake_accepted&&<span>{collectionDeadlineText(t)}</span>}</div>
        <div><small>Пункт получения</small><strong>{t.destination_label??env.point(t.destination_pickup_point_id)}</strong>
          {showClaimDeadline&&<span>{claimDeadlineText(t)}</span>}</div>
      </div>
      {receiver&&env.has('PARTICIPANT')&&t.can_pickup&&<>
        <Action run={()=>post(`/api/transfers/${id}/code`)} after={setPickup}>Получить код выдачи</Action>
        {pickup&&Date.parse(pickup.expiresAt)>Date.now()&&<p className="code" role="status"><strong>{pickup.code}</strong> до {date(pickup.expiresAt)}</p>}
      </>}
      {operator&&<Upload path={`/api/transfers/${id}/photos`} after={()=>env.changed('Фотография передачи добавлена')}/>}
      {canReturn&&<Disclosure title="Вернуть вещь отправителю">
        <Form fields={[note('note','Сведения о возврате',required)]} button="Записать возврат" submit={b=>post(`/api/transfers/${id}/return`,b)} after={()=>env.changed('Возврат записан')}/>
      </Disclosure>}
      {canIntake&&<Disclosure title="Оформить приёмку"><IntakeForm id={id} env={env}/></Disclosure>}
      {operator&&t.can_pickup&&<Disclosure title="Выдать или оформить отказ"><HandoverForm id={id} env={env}/></Disclosure>}
      {canClaim&&<button className="secondary" onClick={()=>env.go('disputes',null,null,{chainId:t.chain_id,transferId:id})}>Претензия по передаче</button>}
      {receiver&&env.has('PARTICIPANT')&&Number(t.storage_fee_due)>0&&<Action run={()=>post(`/api/transfers/${id}/storage-payment`)}
        after={()=>env.changed('Хранение оплачено')}>Оплатить хранение ({t.storage_fee_due} баллов)</Action>}
      <h3>Акты осмотра</h3><Grid rows={acts} columns={[desc('outcome','Решение'),['observed_condition','Состояние'],['note','Замечание'],['inspected_at','Когда',date]]}/>
      <Photos files={photos}/>
    </>;
  }}</Result></Panel>;
}
function IntakeForm({id,env}) {
  const [accepted,setAccepted]=useState('');
  return <Form fields={[select('condition','Фактическое состояние',conditions,required),
    select('accepted','Решение по приёмке',[['true','Принять вещь'],['false','Отказать в приёмке']],
      {...required,as:'boolean',value:accepted,onChange:e=>setAccepted(e.target.value)}),
    note('note',accepted==='false'?'Причина отказа':'Замечание',{required:accepted==='false'})]}
    button={accepted==='true'?'Принять вещь':accepted==='false'?'Отказать в приёмке':'Сохранить результат приёмки'}
    submit={b=>post(`/api/transfers/${id}/intake`,b)} after={()=>env.changed(accepted==='true'?'Приёмка подтверждена':'Отказ в приёмке записан')}/>;
}
function HandoverForm({id,env}) {
  const [accepted,setAccepted]=useState('');
  return <Form fields={[field('code','Восьмизначный код',{...required,pattern:'[0-9]{8}'}),
    select('accepted','Решение получателя',[['true','Получатель принимает вещь'],['false','Получатель отказывается']],
      {...required,as:'boolean',value:accepted,onChange:e=>setAccepted(e.target.value)}),
    ...(accepted==='false'?[note('reason','Причина отказа',required)]:[])]}
    button={accepted==='true'?'Выдать вещь':accepted==='false'?'Зафиксировать отказ':'Сохранить результат выдачи'}
    submit={b=>post(`/api/transfers/${id}/handover`,b)}
    after={r=>r.disputeId ? env.go('disputes',r.disputeId,'Отказ оформлен, претензия открыта') : env.changed(r.message ?? 'Вещь выдана')}/>;
}
const shipmentActions={IN_TRANSIT:'Отправить рейс',CANCELLED:'Отменить рейс',ARRIVED:'Подтвердить прибытие',INCIDENT:'Зафиксировать инцидент'};
function ShipmentStatusForm({route,env}) {
  const [status,setStatus]=useState('');
  const choices=(route.status==='PLANNED'?['IN_TRANSIT','CANCELLED']:['ARRIVED','INCIDENT']).map(value=>[value,shipmentActions[value]]);
  return <Form fields={[select('status','Действие с рейсом',choices,{...required,value:status,onChange:e=>setStatus(e.target.value)}),
    ...(status==='INCIDENT'?[note('reason','Описание происшествия',required)]:[note('reason','Комментарий')])]}
    button={shipmentActions[status]??'Выполнить действие'} submit={b=>post(`/api/shipments/${route.id}/status`,b)} after={()=>env.changed('Рейс обновлён')}/>;
}
function ShipmentPlanner({env,onCreated}) {
  const [origin,setOrigin]=useState('');
  const [destination,setDestination]=useState('');
  const [plannedAt,setPlannedAt]=useState('');
  const [page,setPage]=useState(0);
  const [selected,setSelected]=useState([]);
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  const validRoute=origin&&destination&&origin!==destination;
  const candidates=useData(validRoute?'/api/transfers?'+new URLSearchParams({dispatch:true,pointId:origin,destinationId:destination,offset:page*50}):null,env.exchangeRevision);
  function changeRoute(set,value) {
    set(value);setSelected([]);setPage(0);setError('');
  }
  function toggle(t,checked) {
    setSelected(previous=>checked?(previous.length<50&&!previous.some(row=>row.id===t.id)?[...previous,t]:previous):previous.filter(row=>row.id!==t.id));
  }
  async function create() {
    if (!validRoute||!selected.length||busy) return;
    setBusy(true);setError('');
    try {
      const shipment=await post('/api/shipments',{origin:Number(origin),destination:Number(destination),
        plannedAt:plannedAt?new Date(plannedAt).toISOString():null,transferIds:selected.map(t=>t.id)});
      setSelected([]);setPage(0);setPlannedAt('');
      onCreated(shipment.id);
    } catch (e) {setError(e.message);}
    finally {setBusy(false);}
  }
  const points=env.points.map(p=><option value={p.id} key={p.id}>{pickupPointLabel(p)}</option>);
  return <div className="form shipment-planner">
    <div className="fields">
      <label>Пункт отправления<select value={origin} disabled={busy} onChange={e=>changeRoute(setOrigin,e.target.value)}>
        <option value="">Выберите пункт</option>{points}</select></label>
      <label>Пункт назначения<select value={destination} disabled={busy} onChange={e=>changeRoute(setDestination,e.target.value)}>
        <option value="">Выберите пункт</option>{points}</select></label>
      <label>Запланированное время<input type="datetime-local" value={plannedAt} onChange={e=>setPlannedAt(e.target.value)} disabled={busy}/></label>
    </div>
    {!validRoute&&<p className="muted">{origin&&destination?'Укажите разные пункты отправления и назначения.':'Выберите пункты, чтобы увидеть принятые вещи для рейса.'}</p>}
    {validRoute&&<Result state={candidates}>{rows=><>
      <h3>Вещи, готовые к отправке</h3>
      {rows.length?<ul className="shipment-items">{rows.map(t=>{
        const checked=selected.some(row=>row.id===t.id);
        return <li key={t.id}><label className="check shipment-item">
          <input type="checkbox" aria-label={t.title} value={t.id} checked={checked} disabled={busy||(!checked&&selected.length>=50)}
            onChange={e=>toggle(t,e.target.checked)}/>
          <ItemPhoto key={t.photo_id} photoId={t.photo_id}/><span>{t.title}</span>
        </label></li>;
      })}</ul>:<p className="muted">Для этого маршрута пока нет принятых вещей, ожидающих отправки.</p>}
      <Pager page={page} onChange={value=>setPage(value)} hasNext={rows.length===50}/>
    </>}</Result>}
    <p role="status" className="muted">Выбрано {selected.length} из 50</p>
    {selected.length>0&&<details className="shipment-selected"><summary>Выбранные вещи<ChevronDown size={16} aria-hidden="true"/></summary>
      <ul>{selected.map(t=><li key={t.id}><span>{t.title}</span><button type="button" className="text-button" disabled={busy}
        aria-label={'Убрать '+t.title} onClick={()=>toggle(t,false)}>Убрать</button></li>)}</ul>
    </details>}
    {error&&<p role="alert" className="alert">{error}</p>}
    <button type="button" disabled={busy||!validRoute||!selected.length} onClick={create}>{busy?'Создаём рейс…':'Создать рейс'}</button>
  </div>;
}
export function Shipments({env,focus}) {
  const [page,setPage]=useState(0);
  const list=useData('/api/shipments?offset='+page*50,env.revision);
  return <>
    <Disclosure title="Сформировать рейс"><ShipmentPlanner env={env} onCreated={id=>{setPage(0);env.go('shipments',id,'Рейс создан');}}/></Disclosure>
    <Panel title="Рейсы">
      <Result state={list}>{rows=>{
        const route=rows.find(r=>r.id===focus);
        return <>
          {route && <div className="detail"><h3>Рейс №{route.id}</h3>
            <p>{route.source} → {route.destination} <Status value={route.status}/></p>
            {['PLANNED','IN_TRANSIT'].includes(route.status)&&<ShipmentStatusForm key={route.id+':'+route.status} route={route} env={env}/>}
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
