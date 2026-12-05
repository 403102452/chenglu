import {networkInterfaces} from 'node:os';

// No arbitrary chain references: one entry backend / one fixed exit only.
// This rejects locally knowable self-references, including wildcard listeners.
// A remote operator's topology still requires independent deployment acceptance.
export function localForwardingLoop({destinationIPv4,destinationPort,host,port,localIPv4=[]}) {
  if(!port||destinationPort!==port)return false;
  if(destinationIPv4===host)return true;
  const loopback=ip=>typeof ip==='string'&&ip.startsWith('127.');
  if(loopback(host)&&loopback(destinationIPv4))return true;
  return host==='0.0.0.0'&&(loopback(destinationIPv4)||localIPv4.includes(destinationIPv4));
}
export function localIPv4Addresses(){return Object.values(networkInterfaces()).flat().filter(v=>v?.family==='IPv4').map(v=>v.address)}
