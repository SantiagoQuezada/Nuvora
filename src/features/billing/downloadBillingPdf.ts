import type {Content,CustomTableLayout,TableCell,TDocumentDefinitions} from 'pdfmake/interfaces'

const text=(node:Element)=>node.textContent?.replace(/\s+/g,' ').trim()??''
const pointsPerMillimeter=72/25.4
const thermalTableLayout:CustomTableLayout={
  hLineWidth:(index,node)=>index===0||index===node.table.body.length?0:index===node.table.headerRows?1:.5,
  vLineWidth:()=>0,
  hLineColor:()=> '#aaa',
  paddingLeft:index=>index===0?0:3,
  paddingRight:(index,node)=>index===node.table.body[0].length-1?0:3,
}

function contentFrom(node:Element,printWidth?:number):Content[]{
  const thermal=printWidth!==undefined
  if(node instanceof HTMLImageElement){
    return /^data:image\/jpeg;base64,\/9j\//.test(node.src)?[{image:node.src,fit:thermal?[55,28]:[90,45],margin:[0,0,0,6]}]:[]
  }
  if(node instanceof HTMLTableElement){
    const width=node.rows[0]?.cells.length
    if(!width)return []
    const body:TableCell[][]=Array.from(node.rows,row=>Array.from(row.cells,(cell,index)=>({
      text:Array.from(cell.childNodes).map(child=>child.textContent?.trim()).filter(Boolean).join(' '),
      fillColor:row.parentElement===node.tHead?'#eaf0fc':undefined,
      bold:row.parentElement===node.tHead,
      alignment:index===width-1?'right':'left',
      margin:[0,2,0,2],
    })))
    const widths=thermal?(
      width===4?['30%','16%','27%','27%']:
      width===3?['36%','25%','39%']:
      width===2?['60%','40%']:Array.from({length:width},()=>100/width+'%')
    ):width===4?['*',70,85,85]:Array.from({length:width},(_,i)=>i===0?'*':110)
    return [{table:{headerRows:node.tHead?.rows.length??0,widths,body,dontBreakRows:true},layout:thermal?thermalTableLayout:'lightHorizontalLines',margin:[0,8,0,8]}]
  }
  if(node.matches('dl')){
    const totals:Content[]=Array.from(node.children).flatMap(row=>{
      const label=row.querySelector('dt'),value=row.querySelector('dd')
      return label&&value?[{columns:[{text:text(label),width:'*'},{text:text(value),alignment:'right',width:'auto'}],
        bold:row.classList.contains('bill-doc-grand'),margin:[0,3,0,3]} as Content]:[]
    })
    return totals.length?[{stack:totals,unbreakable:true,margin:[0,4,0,2]}]:[]
  }
  if(node.matches('h2,h3,p,strong,span,small,footer')&&!node.querySelector('p,table,dl')){
    const value=text(node)
    if(!value)return []
    const heading=node.matches('h2,h3')
    return [{text:value,bold:heading||node.matches('strong'),fontSize:heading?(thermal?12:17):undefined,margin:[0,2,0,3]}]
  }
  return Array.from(node.children).flatMap(child=>contentFrom(child,printWidth))
}

export async function downloadBillingPdf(document:HTMLElement,printWidth?:number){
  const thermal=printWidth!==undefined
  const side=thermal?(80-printWidth)*pointsPerMillimeter/2:32
  const heading=document.querySelector('h2')
  const title=heading?text(heading):'Documento Nuvora'
  const filename=title.match(/\b(?:FAC|REC|NC|DEV)-[\w-]+\b/i)?.[0]??title.replace(/[^\p{L}\p{N} ._-]/gu,'').trim().replace(/\s+/g,'-')
  const definition:TDocumentDefinitions={
    pageSize:thermal?{width:226.77,height:841.89}:'A4',
    pageMargins:thermal?[side,13,side,14]:[side,34,side,34],
    info:{title},
    defaultStyle:{fontSize:thermal?8:10,color:'#172743'},
    content:contentFrom(document,printWidth),
    footer:(page,pages)=>({text:page+' / '+pages,alignment:'right',fontSize:7,color:'#536781',margin:[0,2,side,0]}),
  }
  const [{default:pdf},{default:fonts}]=await Promise.all([
    import('pdfmake/build/pdfmake'),import('pdfmake/build/vfs_fonts'),
  ])
  pdf.addVirtualFileSystem(fonts)
  await pdf.createPdf(definition).download((filename||'Nuvora')+'.pdf')
}
