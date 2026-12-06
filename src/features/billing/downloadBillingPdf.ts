import type {Content,TableCell,TDocumentDefinitions} from 'pdfmake/interfaces'

const text=(node:Element)=>node.textContent?.replace(/\s+/g,' ').trim()??''

function contentFrom(node:Element,thermal:boolean):Content[]{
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
    const widths=width===4?(thermal?[60,26,41,41]:['*',70,85,85]):Array.from({length:width},(_,i)=>i===0?'*':thermal?56:110)
    return [{table:{headerRows:node.tHead?.rows.length??0,widths,body,dontBreakRows:true},layout:'lightHorizontalLines',margin:[0,8,0,8]}]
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
  return Array.from(node.children).flatMap(child=>contentFrom(child,thermal))
}

export async function downloadBillingPdf(document:HTMLElement,thermal:boolean){
  const heading=document.querySelector('h2')
  const filename=(heading?text(heading):'Documento Nuvora').replace(/[^\p{L}\p{N} ._-]/gu,'').trim().replace(/\s+/g,'-')
  const definition:TDocumentDefinitions={
    pageSize:thermal?{width:226.77,height:841.89}:'A4',
    pageMargins:thermal?[11,13,11,14]:[32,34,32,34],
    info:{title:heading?text(heading):'Documento Nuvora'},
    defaultStyle:{fontSize:thermal?8:10,color:'#172743'},
    content:contentFrom(document,thermal),
    footer:(page,pages)=>({text:page+' / '+pages,alignment:'right',fontSize:7,color:'#536781',margin:[0,2,thermal?11:32,0]}),
  }
  const [{default:pdf},{default:fonts}]=await Promise.all([
    import('pdfmake/build/pdfmake'),import('pdfmake/build/vfs_fonts'),
  ])
  pdf.addVirtualFileSystem(fonts)
  await pdf.createPdf(definition).download((filename||'Nuvora')+'.pdf')
}
