import { readFileSync } from 'node:fs';
import { WebSocket } from '../../bridge/node_modules/ws/wrapper.mjs';

const config=JSON.parse(readFileSync(new URL('../../.local-config.json',import.meta.url),'utf8'));
const {token}=JSON.parse(readFileSync(new URL('../../.secrets.json',import.meta.url),'utf8'));
export async function connect(url){
  const ws=new WebSocket(url,{headers:{Authorization:'Bearer '+token},handshakeTimeout:5000});
  const pending=new Map();
  let serial=0;
  const catalog=await new Promise((resolve,reject)=>{
    const fail=()=>{
      clearTimeout(timer);
      reject(Error('catalog unavailable'));
      for(const fn of pending.values()) fn({error:true});
      pending.clear();
    };
    const timer=setTimeout(()=>{fail();ws.terminate();},15000);
    ws.on('error',fail);
    ws.on('close',fail);
    ws.on('message',raw=>{
      const message=JSON.parse(raw);
      if(message.type==='snapshot'){
        const host=message.hosts?.[0];
        if(!host?.id || !Array.isArray(host.threads)){fail();ws.terminate();return;}
        clearTimeout(timer);
        resolve(host);
      }
      if(message.type==='response'){
        const callback=pending.get(message.id);
        if(callback){pending.delete(message.id);callback(message);}
      }
    });
  });
  function call(method,params,timeout=35000){
    return new Promise((resolve,reject)=>{
      if(ws.readyState!==WebSocket.OPEN) return reject(Error('disconnected'));
      const id='bench-'+(++serial);
      const timer=setTimeout(()=>{pending.delete(id);reject(Error('RPC timeout'));},timeout);
      pending.set(id,message=>{clearTimeout(timer);if(message.error)reject(Error('RPC error'));else resolve(message.result);});
      ws.send(JSON.stringify({type:'request',id,hostId:catalog.id,method,params}));
    });
  }
  return {catalog,call,close:()=>ws.close()};
}

export const urls = config.directUrls;
