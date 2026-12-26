// Interleaved 2 of 5. Interleave each pair of digits as bar and space widths.
const patterns=['11331','31113','13113','33111','11313','31311','13311','11133','31131','13131']
export function ticketBars(code:string){
  if(!/^[0-9]{18}$/.test(code))throw new Error('Código de recepción inválido.')
  const bars=[1,1,1,1]
  for(let i=0;i<code.length;i+=2){
    const left=patterns[Number(code[i])],right=patterns[Number(code[i+1])]
    for(let j=0;j<5;j++)bars.push(Number(left[j]),Number(right[j]))
  }
  bars.push(3,1,1)
  let x=12
  const paths:string[]=[]
  bars.forEach((width,i)=>{
    if(i%2===0)paths.push('M'+x+' 0h'+width+'v32h-'+width+'z')
    x+=width
  })
  return {width:x+12,path:paths.join('')}
}
