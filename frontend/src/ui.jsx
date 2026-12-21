import React, { useEffect, useState } from 'react';
import {LoaderCircle,ChevronDown,ChevronLeft,ChevronRight,ImageOff} from 'lucide-react';

const translated = {
  PARTICIPANT:'Участник', OPERATOR:'Оператор логистики', ARBITER:'Арбитр', ADMIN:'Администратор',
  ACTIVE:'Активно', BLOCKED:'Заблокирован', NEW:'Новая', GOOD:'Хорошее', USED:'Со следами использования',
  DAMAGED:'С дефектами', DRAFT:'Черновик', AVAILABLE:'Доступна', ARCHIVED:'В архиве',
  PENDING:'На рассмотрении', APPROVED:'Одобрено', REJECTED:'Отклонено', ACCEPTED:'Принято',
  AVAILABLE_FOR_PICKUP:'Готово к выдаче', READY_FOR_PICKUP:'Готово к выдаче', NOT_STARTED:'Ожидает приёмки',
  IN_TRANSIT:'В пути', ARRIVED:'Прибыл', PLANNED:'Запланирован', RECEIVED:'Получено', FAILED:'Сбой',
  INCIDENT:'Инцидент', CANCELLED:'Отменено', COMPLETED:'Завершено', CONFIRMED:'Подтверждена',
  AWAITING_CONFIRMATION:'Ожидает согласий', FORMING:'Формируется', IN_PROGRESS:'В исполнении',
  OPEN:'Открыт', IN_REVIEW:'На рассмотрении', RESOLVED:'Решён', CLAIM:'Претензия', APPEAL:'Апелляция',
  CONTINUE:'Продолжить', RETURN:'Вернуть вещь', COMPENSATE:'Компенсировать', DISMISS:'Отклонить',
  UPHOLD:'Оставить в силе', REVERSE:'Отменить решение', PARTIAL:'Удовлетворить частично',
  FULFILLED:'Исполнено', EXPIRED:'Истекло', OFFER_EXPIRED:'Срок ответа истёк', RETURNED:'Возвращено', COMPENSATED:'Компенсировано',
  CANCELLING:'Отмена в процессе', RETURN_REQUIRED:'Ожидает возврата', INTAKE_ACCEPTED:'Принято в пункте',
};
export const label = (v) => translated[v] ?? v;
export const money = (n) => new Intl.NumberFormat('ru-RU', {maximumFractionDigits:2}).format(n);
export const date = (v) => v && new Intl.DateTimeFormat('ru-RU', {dateStyle:'short',timeStyle:'short'}).format(new Date(v));
export const pickupPointLabel = ({name,city,address}) => [name,city,address].filter(Boolean).join(' · ');
export const named = (rows) => rows?.map(({id,name}) => [id, name]) ?? [];
const options = (values) => values.map(v => Array.isArray(v) ? v : [v,label(v)]);
export const conditions = ['NEW','GOOD','USED','DAMAGED'];
export const field = (name,title,options = {}) => ({name,title,...options});
export const number = (name,title,options) => field(name,title,{type:'number',min:0,...options});
export const select = (name,title,choices,options) => field(name,title,{choices,...options});
export const note = (name,title,options) => field(name,title,{type:'textarea',maxLength:2000,...options});

const applicationBase = new URL('.', window.location.href).pathname;
export const appPath = path => applicationBase + path.replace(/^\//, '');

async function request(path, method = 'GET', body) {
  const headers = {Accept:'application/json'};
  let data;
  if (method !== 'GET') {
    const csrf = await request('/api/auth/csrf');
    if (!csrf?.headerName || !csrf.token) throw new Error('Войдите снова и повторите действие');
    headers[csrf.headerName] = csrf.token;
    if (body instanceof FormData) data = body;
    else if (body != null) {
      headers['Content-Type'] = 'application/json';
      data = JSON.stringify(body);
    }
  }
  let response;
  try { response=await fetch(appPath(path),{method,headers,body:data}); }
  catch { throw new Error('Нет связи с сервером. Проверьте подключение и повторите попытку.'); }
  if (response.status === 401 || response.redirected && new URL(response.url).pathname === appPath('/login')) {
    window.location.assign(appPath('/login'));
    throw new Error('Войдите снова');
  }
  let result;
  if (response.headers.get('Content-Type')?.includes('json')) {
    try { result=await response.json(); } catch { result=null; }
  }
  if (!response.ok || (method==='GET' && result==null)) {
    const fallback=response.status===403?'У вас нет доступа к этому действию':
      response.status===404?'Запись не найдена':'Не удалось получить ответ сервера. Повторите попытку.';
    const error=new Error(result?.detail || result?.message || fallback);
    error.status=response.status;
    throw error;
  }
  return result;
}
export {request};
export const post = (path, body) => request(path,'POST',body);

export function useData(path, revision) {
  const [state,setState] = useState({data:null,path:null});
  const [attempt,setAttempt]=useState(0);
  useEffect(()=>{
    if (!path) { setState({path:null,data:null}); return; }
    let active = true;
    setState(previous=>previous.path===path && previous.data!=null
      ? {path,data:previous.data,refreshing:true} : {path,loading:true,data:null});
    request(path).then(data=>{
      if (active) setState({path,data});
    },error=>{
      if (!active) return;
      const transient=!error.status || error.status>=500;
      setState(previous=>({path,error:error.message,
        data:transient && previous.path===path?previous.data:null}));
    });
    return ()=>{active=false;};
  },[path,revision,attempt]);
  return {...(state.path===path ? state : {loading:!!path,data:null}),retry:()=>setAttempt(n=>n+1)};
}
export function Result({state,children}) {
  if (state.loading || (!state.error && state.data==null))
    return <p className="loading" role="status"><LoaderCircle size={18} aria-hidden="true"/>Загрузка…</p>;
  return <>
    {state.error && <div className="alert retry-row" role="alert">
      <span>{state.data!=null && 'Данные могли устареть. '}{state.error}</span>
      {state.retry && <button type="button" className="secondary" onClick={state.retry}>Повторить</button>}
    </div>}
    {state.data!=null && children(state.data)}
  </>;
}
export function Status({value}) {
  const tone = ['FAILED','BLOCKED','REJECTED','CANCELLED','DAMAGED','EXPIRED','OFFER_EXPIRED'].includes(value) ? 'warn' :
    ['PENDING','AWAITING_CONFIRMATION','IN_REVIEW','NOT_STARTED','INCIDENT','OPEN','DRAFT','CANCELLING','RETURN_REQUIRED'].includes(value) ? 'attention' :
    ['APPROVED','ACTIVE','AVAILABLE','ACCEPTED','CONFIRMED','RECEIVED','COMPLETED','RESOLVED','FULFILLED','READY_FOR_PICKUP','GOOD','NEW','INTAKE_ACCEPTED'].includes(value) ? 'positive' : 'neutral';
  return <span className={'pill '+tone}>{label(value) ?? '—'}</span>;
}
export function Panel({title,children}) {
  return <section className="panel"><h2>{title}</h2>{children}</section>;
}
export function Grid({rows,columns,empty='Записей пока нет'}) {
  if (!rows?.length) return <p className="muted">{empty}</p>;
  return <div className="table-scroll" tabIndex={0} role="region" aria-label="Таблица данных"><table><thead><tr>{columns.map(([key,title])=><th key={key} scope="col">{title}</th>)}</tr></thead>
    <tbody>{rows.map((row,i)=><tr key={row.id ?? i}>{columns.map(([key,,render])=><td key={key}>
      {render ? render(row[key],row) : row[key] == null ? '—' : String(label(row[key]))}
    </td>)}</tr>)}</tbody></table></div>;
}
export function Pager({page,onChange,hasNext}) {
  if (page === 0 && !hasNext) return null;
  return <nav className="pager" aria-label="Страницы">
    <button className="secondary" disabled={!page} onClick={()=>onChange(page-1)}><ChevronLeft size={17} aria-hidden="true"/>Назад</button>
    <span>Страница {page+1}</span><button className="secondary" disabled={!hasNext} onClick={()=>onChange(page+1)}>Дальше<ChevronRight size={17} aria-hidden="true"/></button>
  </nav>;
}

function decode(form,fields) {
  const data = {};
  for (const f of fields) {
    const value = form.get(f.name);
    if (f.type === 'checkbox') data[f.name]=value === 'on';
    else if (value === '' || value==null) data[f.name]=null;
    else if (f.as === 'boolean') data[f.name]=value==='true';
    else if (f.type === 'number' || f.as === 'number') data[f.name]=Number(value);
    else if (f.type === 'datetime-local') data[f.name]=new Date(value).toISOString();
    else data[f.name]=value;
  }
  return data;
}

export function Form({fields,button,submit,children,after,reset=false,className="",disabled=false}) {
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState('');
  async function send(event) {
    event.preventDefault();
    if (busy || disabled) return;
    const form=event.currentTarget;
    setBusy(true);
    setError('');
    try {
      const result=await submit(decode(new FormData(form),fields));
      if (reset) form.reset();
      after?.(result);
    } catch (e) {setError(e.message);}
    finally {setBusy(false);}
  }
  return <form className={("form "+className).trim()} onSubmit={send}>
    <div className="fields">{fields.map(f=>{
      const value=f.onChange ? {value:f.value??'',onChange:f.onChange} : {defaultValue:f.value??''};
      const common={name:f.name,required:f.required,...value,maxLength:f.maxLength,'aria-label':f.title};
      if (f.type==='checkbox') return <label className="check" key={f.name}><input name={f.name} type="checkbox" defaultChecked={f.value}/>{f.title}</label>;
      return <label key={f.name}>{f.title}{
        f.choices ? <select {...common}><option value="">Выберите</option>{options(f.choices).map(([v,t])=><option key={v} value={v}>{t}</option>)}</select> :
        f.type==='textarea' ? <textarea {...common} rows="3"/> :
        <input {...common} type={f.type ?? 'text'} min={f.min} max={f.max} step={f.step} pattern={f.pattern} placeholder={f.placeholder}/>
      }</label>;
    })}</div>
    {children}{error && <p className="alert" role="alert">{error}</p>}
    <button disabled={busy||disabled}>{busy ? 'Выполняется…' : button}</button>
  </form>;
}
export function Action({children,run,after}) {
  return <div className="inline-action"><Form fields={[]} button={children} submit={run} after={after}/></div>;
}
export function Upload({path,after,statement='Добавить фото'}) {
  const [error,setError]=useState('');
  const [busy,setBusy]=useState(false);
  async function send(event) {
    event.preventDefault();
    const form=event.currentTarget;
    setError('');
    setBusy(true);
    try {
      const data=await post(path,new FormData(form));
      form.reset();
      after(data);
    } catch(e) {setError(e.message);}
    finally {setBusy(false);}
  }
  return <form className="upload" onSubmit={send}>
    <label>Фотография<input type="file" name="file" accept="image/png,image/jpeg,image/webp" required/></label>
    <button className="secondary" disabled={busy}>{busy?'Загрузка…':statement}</button>
    {error && <p className="alert" role="alert">{error}</p>}
  </form>;
}
function PhotoPreview({file}) {
  const [unavailable,setUnavailable]=useState(false);
  return <a className="photo-preview" href={appPath('/api/photos/'+file.id)} target="_blank" rel="noreferrer" aria-label={file.file_name}>
    {unavailable?<span><ImageOff size={20} aria-hidden="true"/>Нет превью</span>:
      <img src={appPath('/api/photos/'+file.id)} alt={file.file_name} loading="lazy"
        onError={()=>setUnavailable(true)} onLoad={event=>{
          const image=event.currentTarget;
          if(image.naturalWidth<=1||image.naturalHeight<=1) setUnavailable(true);
        }}/>}
    {file.file_name.startsWith('demo-catalog-') && <small className="demo-photo-label">Демо-фото</small>}
  </a>;
}
export function Photos({files}) {
  const visible=(files??[]).filter(file=>!(
    file.size_bytes<=100 && /^(item-\d+-\d+|intake-\d+|claim-\d+)\.png$/.test(file.file_name)
  ));
  if (!visible.length) return <p className="photo-empty"><ImageOff size={19} aria-hidden="true"/>Нет доступных фотографий</p>;
  return <div className="photos">{visible.map(f=><PhotoPreview file={f} key={f.id}/>)}</div>;
}
export function Disclosure({title,children}) {
  return <details className="disclosure"><summary>{title}<ChevronDown size={18} aria-hidden="true"/></summary>{children}</details>;
}
export const yesNo = [['true','Да'],['false','Нет']];
export const required = {required:true};
export const positiveId = {required:true,min:1,step:1};
export const amount = {required:true,step:0.01};
export const rowsTime = ['created_at','Дата',date];
export const desc = (key,title) => [key,title,v=><Status value={v}/>];
