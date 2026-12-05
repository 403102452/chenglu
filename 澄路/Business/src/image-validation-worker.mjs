import {readFileSync} from 'node:fs';
import {inflateSync} from 'node:zlib';
import png from './vendor/pngjs-7.0.0/lib/png.js';
import crc from './vendor/pngjs-7.0.0/lib/crc.js';
import jpeg from './vendor/jpeg-js-0.4.4/index.js';

try{
  const input=readFileSync(0),mime=process.argv[2];
  if(input.length<4||input.length>512000)throw Error('size');
  let decoded;
  if(mime==='image/png'){
    if(input.length<45||!input.subarray(0,8).equals(Buffer.from('89504e470d0a1a0a','hex')))throw Error('signature');
    // Check framing and dimensions before the codec can allocate or inflate.
    let pos=8,header=false,ended=false,idat=false,idatEnded=false,width,height,depth,channels,interlace;const compressed=[];
    while(pos<input.length){
      if(pos+12>input.length)throw Error('truncated chunk');
      const size=input.readUInt32BE(pos),end=pos+12+size,type=input.toString('ascii',pos+4,pos+8);
      if(end>input.length||!/^[A-Za-z]{4}$/.test(type)||(!header&&type!=='IHDR'))throw Error('chunk');
      if(crc.crc32(input.subarray(pos+4,end-4))!==input.readInt32BE(end-4))throw Error('CRC');
      if(type==='IHDR'){
        if(header||size!==13)throw Error('header');header=true;
        const w=input.readUInt32BE(pos+8),h=input.readUInt32BE(pos+12);
        if(!w||!h||w*h>12000000||w>32768||h>32768)throw Error('pixels');
        width=w;height=h;depth=input[pos+16];const color=input[pos+17];
        channels=({0:1,2:3,3:1,4:2,6:4})[color];
        if(!({0:[1,2,4,8,16],2:[8,16],3:[1,2,4,8],4:[8,16],6:[8,16]})[color]?.includes(depth))throw Error('depth');
        interlace=input[pos+20];if(input[pos+18]||input[pos+19]||interlace>1)throw Error('encoding');
      }
      if(type==='acTL'||type==='fcTL'||type==='fdAT')throw Error('animated PNG is not supported');
      if(type==='IDAT'){if(idatEnded)throw Error('noncontiguous data');idat=true;compressed.push(input.subarray(pos+8,end-4))}
      else if(idat)idatEnded=true;
      if(type==='IEND'){if(size||!idat||end!==input.length)throw Error('end');ended=true}
      pos=end;
    }
    if(!ended)throw Error('missing end');
    // pngjs's interlaced path has no output bound: bound every input first.
    const packed=Buffer.concat(compressed),inflated=inflateSync(packed,{maxOutputLength:100000000,info:true});
    if(inflated.engine.bytesWritten!==packed.length)throw Error('trailing zlib data');
    // Some decoders tolerate missing rows. Require exact scanline lengths and
    // filter bytes for ordinary PNG and each Adam7 pass before decoding pixels.
    const passes=interlace?[[0,0,8,8],[4,0,8,8],[0,4,4,8],[2,0,4,4],[0,2,2,4],[1,0,2,2],[0,1,1,2]]:[[0,0,1,1]];
    let offset=0;
    for(const [x,y,dx,dy] of passes){const w=Math.max(0,Math.ceil((width-x)/dx)),h=Math.max(0,Math.ceil((height-y)/dy));if(!w||!h)continue;const row=Math.ceil(w*channels*depth/8);for(let n=0;n<h;n++){if(offset+row+1>inflated.buffer.length||inflated.buffer[offset]>4)throw Error('scanline');offset+=row+1}}
    if(offset!==inflated.buffer.length)throw Error('pixel data length');
    decoded=png.PNG.sync.read(input,{checkCRC:true});
  }else if(mime==='image/jpeg'){
    if(input[0]!==255||input[1]!==216||input.at(-2)!==255||input.at(-1)!==217)throw Error('JPEG boundaries');
    decoded=jpeg.decode(input,{useTArray:true,tolerantDecoding:false,maxResolutionInMP:12,maxMemoryUsageInMB:192});
  }else throw Error('type');
  if(!decoded.width||!decoded.height||decoded.width*decoded.height>12000000||decoded.data.length!==decoded.width*decoded.height*4)throw Error('pixels');
  process.stdout.write(JSON.stringify({width:decoded.width,height:decoded.height}));
}catch{
  // Never echo an untrusted filename, metadata or decoder error into logs.
  process.exitCode=1;
}
