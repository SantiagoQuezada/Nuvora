import type {ReactNode} from 'react'
import {useStaffPhoto} from './staffPhotos'

export function StaffAvatar({shop,member,version,fallback,className='size-full'}:{
  shop?:string;member?:string;version?:number;fallback:ReactNode;className?:string
}){
  const photo=useStaffPhoto(shop,member,version)
  return photo?<img src={photo} alt="" referrerPolicy="no-referrer" className={className+' rounded-[inherit] object-cover'}/>:<>{fallback}</>
}
