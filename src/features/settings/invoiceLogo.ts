const allowedTypes=['image/jpeg','image/png','image/webp']

export async function prepareInvoiceLogo(file:File){
  if(!allowedTypes.includes(file.type)||file.size>4*1024*1024){
    throw Error('Elige una imagen JPG, PNG o WebP de hasta 4 MB.')
  }
  let source:ImageBitmap
  try{source=await createImageBitmap(file)}catch{throw Error('El archivo no es una imagen válida.')}
  try{
    const scale=Math.min(1,480/Math.max(source.width,source.height))
    const canvas=document.createElement('canvas')
    canvas.width=Math.max(1,Math.round(source.width*scale))
    canvas.height=Math.max(1,Math.round(source.height*scale))
    const context=canvas.getContext('2d')
    if(!context)throw Error('No se pudo preparar el archivo.')
    context.fillStyle='#fff'
    context.fillRect(0,0,canvas.width,canvas.height)
    context.drawImage(source,0,0,canvas.width,canvas.height)
    const compressed=canvas.toDataURL('image/jpeg',0.75)
    if(compressed.length>98304)throw Error('La imagen sigue siendo demasiado grande. Usa un logo con menos detalle.')
    return compressed
  }finally{source.close()}
}
