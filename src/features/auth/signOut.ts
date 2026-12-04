import {db} from '../../lib/supabase'
import {loginPath} from '../../app/moduleRoutes'

export async function signOut(fromDemo=false,path=location.pathname){
  if(db){
    const {error}=await db.auth.signOut({scope:'local'})
    if(error)throw new Error('No se pudo cerrar la sesión. Vuelve a intentarlo.')
  }
  window.location.replace(loginPath(fromDemo,path))
}
