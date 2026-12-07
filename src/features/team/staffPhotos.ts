import {useEffect,useState} from 'react'
import {client} from '../../lib/supabase'

const bucket='staff-photos'
const path=(shop:string,member:string)=>shop+'/'+member+'.webp'

export function useStaffPhoto(shop?:string,member?:string,version?:number){
  const [url,setUrl]=useState<string>()
  useEffect(()=>{
    setUrl(undefined)
    if(!shop||!member)return
    let current=true
    const refresh=async()=>{
      try{
        const {data}=await client().storage.from(bucket).createSignedUrl(path(shop,member),300)
        if(current)setUrl(data?.signedUrl)
      }catch{
        if(current)setUrl(undefined)
      }
    }
    void refresh()
    const timer=setInterval(refresh,240000)
    return ()=>{current=false;clearInterval(timer)}
  },[shop,member,version])
  return url
}

export async function saveStaffPhoto(shop:string,member:string,photo:Blob|null){
  const {data,error}=await client().functions.invoke('staff-photo',{
    method:photo?'POST':'DELETE',
    headers:{'x-photo-shop':shop,'x-photo-member':member,...(photo?{'Content-Type':'image/webp'}:{})},
    body:photo??undefined,
  })
  if(error||!data?.saved)throw Error('No se pudo actualizar la foto. Abre el expediente para reintentarlo.')
}
