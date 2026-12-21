import React,{useEffect,useState} from 'react';
import {createRoot} from 'react-dom/client';
import {Catalog} from './catalog.jsx';
import {Exchanges,Shipments,Transfers} from './exchange.jsx';
import {Accounts,Admin,Disputes,Profile} from './office.jsx';
import {appPath,label,pickupPointLabel,Result,useData} from './ui.jsx';
import {Grid2X2,Package,Repeat2,Truck,MapPin,Scale,ShieldCheck,Wallet,Settings,UserRound,LogOut,Menu,X,Plus} from 'lucide-react';
import './style.css';

const navigation=[
  ['catalog','Каталог','Найдите вещи, которые хотите получить.',null,Grid2X2,'Обмен'],
  ['mine','Мои вещи','Управляйте предложениями и желаниями.','PARTICIPANT',Package,'Обмен'],
  ['exchanges','Обмены','Сравнивайте вещи и следите за обменами.',null,Repeat2,'Обмен'],
  ['transfers','Передачи','Следите за вещами от приёмки до выдачи.',['PARTICIPANT','OPERATOR','ADMIN'],MapPin,'Обмен'],
  ['shipments','Рейсы','Объединяйте принятые вещи в перевозки между пунктами.',['OPERATOR','ADMIN'],Truck,'Работа платформы'],
  ['disputes','Споры','Открывайте обращения и следите за решениями.',null,Scale,'Работа платформы'],
  ['moderation','Модерация','Проверяйте карточки перед публикацией.','ADMIN',ShieldCheck,'Работа платформы'],
  ['admin','Управление','Управляйте ролями, справочниками и проверками.','ADMIN',Settings,'Работа платформы'],
  ['accounts','Мои баллы','Смотрите остаток и историю операций.','PARTICIPANT',Wallet,'Аккаунт'],
  ['fund','Фонд','Проверяйте баланс фонда и зачисляйте взносы.','ADMIN',Wallet,'Аккаунт'],
  ['profile','Профиль','Контактные данные и удобный пункт выдачи.',null,UserRound,'Аккаунт'],
];
const screens={catalog:Catalog,mine:Catalog,moderation:Catalog,exchanges:Exchanges,transfers:Transfers,shipments:Shipments,disputes:Disputes,
  accounts:Accounts,fund:Accounts,admin:Admin,profile:Profile};

function locationState() {
  const [page,id]=location.hash.slice(1).split('/');
  const validSections=page==='exchanges'?['new','pending','active','history']:page==='transfers'?['mine','queue']:[];
  return {page:screens[page] ? page : 'catalog',focus:id && /^\d+$/.test(id) ? Number(id) : null,
    context:validSections.includes(id)?{section:id}:undefined};
}
function App() {
  const [location,setLocation]=useState(locationState);
  const [revision,update]=useState(0);
  const [message,setMessage]=useState('');
  const [menuOpen,setMenuOpen]=useState(false);
  const actor=useData('/api/auth/me',revision);
  const [poll,tick]=useState(0);
  const reminders=useData('/api/exchanges/reminders',revision+poll);
  const csrf=useData('/api/auth/csrf');
  useEffect(()=>{
    const timer=window.setInterval(()=>tick(value=>value+1),30000);
    return ()=>window.clearInterval(timer);
  },[]);
  const categories=useData('/api/categories',revision);
  const points=useData('/api/pickup-points',revision);
  useEffect(()=>{
    const sync=()=>setLocation(locationState());
    window.addEventListener('popstate',sync);
    window.addEventListener('hashchange',sync);
    return ()=>{window.removeEventListener('popstate',sync);window.removeEventListener('hashchange',sync);};
  },[]);
  const changed=(msg)=>{setMessage(msg??'');update(r=>r+1);};
  function go(page,focus=null,msg,context) {
    const destination=focus??context?.section;
    history.pushState(null,'','#'+page+(destination?'/'+destination:''));
    setLocation({page,focus,context});
    setMenuOpen(false);
    setMessage(msg??'');
    if (msg) update(r=>r+1);
    window.scrollTo({top:0});
  }
  return <Result state={actor}>{user=>{
    const has=(role)=>user.roles.includes(role);
    const usable=navigation.filter(([, , , r])=>!r||(Array.isArray(r)?r.some(has):has(r)));
    const [page,title,subtitle]=usable.find(([p])=>p===location.page)??usable[0];
    const Screen=screens[page];
    const env={actor:user,has,categories:categories.data??[],points:points.data??[],revision,exchangeRevision:revision+poll,go,changed,
      point:id=>{const point=points.data?.find(p=>p.id===id);return point?pickupPointLabel(point):'Пункт выдачи';}};
    const badges={exchanges:reminders.data?.consents,transfers:reminders.data?.pickups};
    return <div className="shell">
      <header className="sidebar">
        <div className="sidebar-top">
          <a href="#catalog" className="brand" onClick={e=>{e.preventDefault();go('catalog');}}><span className="mark"/>КРУГ</a>
          <button type="button" className="mobile-menu secondary icon-button" aria-label={menuOpen?'Закрыть меню':'Открыть меню'}
            aria-expanded={menuOpen} aria-controls="sections-nav" onClick={()=>setMenuOpen(v=>!v)}>{menuOpen?<X/>:<Menu/>}</button>
        </div>
        <div className={'sidebar-body'+(menuOpen?' show':'')}>
          <nav aria-label="Разделы" id="sections-nav">
            {[...new Set(usable.map(entry=>entry[5]))].map(group=><div className="nav-group" key={group}>
              <h2>{group}</h2>
              {usable.filter(entry=>entry[5]===group).map(([p,t,,,Icon])=>{
                const section=p==='exchanges'&&badges[p]?'pending':p==='transfers'&&has('PARTICIPANT')&&badges[p]?'mine':undefined;
                return <a aria-current={p===page?'page':undefined} href={'#'+p+(section?'/'+section:'')} key={p}
                  onClick={event=>{event.preventDefault();go(p,null,null,section?{section}:undefined);}}>
                  <Icon size={19} strokeWidth={1.8} aria-hidden="true"/><span>{t}</span>
                  {Boolean(badges[p]) && <span className="nav-counter" aria-label="Ожидает действий">{badges[p]}</span>}
                </a>;
              })}
            </div>)}
          </nav>
          <div className="sidebar-foot">
            <div className="user-role"><span className="user-avatar"><UserRound size={20} aria-hidden="true"/></span>
              <span>{user.roles.map(label).join(' · ') || 'Личный кабинет'}</span>
            </div>
            {csrf.data && <form method="post" action={appPath("/logout")}><input type="hidden" name={csrf.data.parameterName} value={csrf.data.token}/>
              <button type="submit" className="logout"><LogOut size={17} aria-hidden="true"/>Выйти</button></form>}
          </div>
        </div>
      </header>
      <main className="main">
        <div className="heading">
          <div><h1>{title}</h1><p>{subtitle}</p></div>
          {page==='catalog' && has('PARTICIPANT') && <button className="primary-heading-action" onClick={()=>go('mine',null,null,{add:true})}><Plus size={19} aria-hidden="true"/>Добавить вещь</button>}
        </div>
        {message && <p className="notice" role="status">{message}</p>}
        <Screen key={page} mode={page} fund={page==='fund'} focus={location.focus} context={location.context} env={env}/>
      </main>
    </div>;
  }}</Result>;
}
createRoot(document.getElementById('root')).render(<App/>);
