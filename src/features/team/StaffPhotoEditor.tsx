import {useEffect,useState} from 'react'

export type PhotoDraft={file:File;zoom:number;x:number;y:number}
export async function cropStaffPhoto(draft:PhotoDraft):Promise<Blob>{
  const bitmap=await createImageBitmap(draft.file)
  try{
    const size=Math.min(bitmap.width,bitmap.height)/draft.zoom
    const canvas=document.createElement('canvas')
    canvas.width=384;canvas.height=384
    const ctx=canvas.getContext('2d')
    if(!ctx)throw Error('El navegador no pudo recortar la imagen.')
    ctx.fillStyle='#fff'
    ctx.fillRect(0,0,384,384)
    ctx.drawImage(bitmap,(bitmap.width-size)*draft.x,(bitmap.height-size)*draft.y,size,size,0,0,384,384)
    return await new Promise((resolve,reject)=>canvas.toBlob(blob=>{
      if(blob?.type==='image/webp')resolve(blob)
      else reject(Error('El navegador no pudo preparar la foto.'))
    },'image/webp',0.88))
  }finally{bitmap.close()}
}

export function StaffPhotoEditor({draft,change,existing,removed,remove}:{draft?:PhotoDraft;change:(draft?:PhotoDraft)=>void;existing?:string;removed:boolean;remove:()=>void}){
  const [preview,setPreview]=useState<string>()
  const [error,setError]=useState('')
  const [rounded,setRounded]=useState(true)
  useEffect(()=>{
    if(!draft){setPreview(undefined);return}
    let active=true
    let url:string|undefined
    cropStaffPhoto(draft).then(blob=>{
      if(active){url=URL.createObjectURL(blob);setPreview(url)}
    }).catch(()=>{if(active){setError('La imagen no se pudo abrir. Prueba con otro archivo.');setPreview(undefined)}})
    return ()=>{active=false;if(url)URL.revokeObjectURL(url)}
  },[draft])
  const source=draft?preview:removed?undefined:existing
  return <section className="space-y-2 sm:col-span-2">
    <h3 className="font-semibold">Foto del empleado <small className="muted">Recomendada</small></h3>
    <div className="flex flex-wrap items-center gap-4">
      {source&&<img src={source} alt="Vista previa de la foto" referrerPolicy="no-referrer" className={'size-24 object-cover '+(rounded?'rounded-full':'rounded-lg')}/>}
      <label>Subir foto<input type="file" accept="image/jpeg,image/png,image/webp" onChange={event=>{
        const file=event.target.files?.[0]
        event.target.value=''
        if(!file)return
        if(!['image/jpeg','image/png','image/webp'].includes(file.type)||file.size>2097152){
          setError('Elige una imagen JPG, PNG o WebP de hasta 2 MB.');return
        }
        setError('');change({file,zoom:1,x:.5,y:.5})
      }}/></label>
      {(draft||source)&&<button type="button" data-action="delete" className="secondary" onClick={()=>{setError('');remove()}}>Quitar foto</button>}
    </div>
    {draft&&<div className="grid gap-2 sm:grid-cols-2">
      <label>Zoom<input type="range" min={1} max={3} step={.05} value={draft.zoom} onChange={e=>change({...draft,zoom:+e.target.value})}/></label>
      <label>Horizontal<input type="range" min={0} max={1} step={.02} value={draft.x} onChange={e=>change({...draft,x:+e.target.value})}/></label>
      <label>Vertical<input type="range" min={0} max={1} step={.02} value={draft.y} onChange={e=>change({...draft,y:+e.target.value})}/></label>
      <button type="button" className="secondary" onClick={()=>setRounded(!rounded)}>{rounded?'Vista cuadrada':'Vista circular'}</button>
    </div>}
    {error&&<p className="error" role="alert">{error}</p>}
  </section>
}
